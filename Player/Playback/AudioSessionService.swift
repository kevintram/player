import AVFoundation
import Foundation
import os

protocol AudioSessionBackend: Sendable {
    func setCategory(isVideo: Bool) async -> Bool
    func activate() async -> Bool
}

private final class SystemAudioSessionBackend: AudioSessionBackend {
    private static let logger = Logger(subsystem: "com.kevintram.player", category: "AudioSession")
    private let queue = DispatchQueue(
        label: "com.kevintram.player.audiosession",
        qos: .userInitiated
    )

    func setCategory(isVideo: Bool) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                let session = AVAudioSession.sharedInstance()
                do {
                    if isVideo {
                        // Video requires `.default` policy; `.longFormAudio` disables AVPictureInPictureController.
                        try session.setCategory(.playback, mode: .moviePlayback, policy: .default, options: [])
                    } else {
                        try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
                    }
                    continuation.resume(returning: true)
                } catch {
                    Self.logger.error("Failed to set AVAudioSession category (isVideo=\(isVideo)): \(error.localizedDescription, privacy: .public)")
                    continuation.resume(returning: false)
                }
            }
        }
    }

    func activate() async -> Bool {
        if #available(iOS 27.0, *) {
            return await withCheckedContinuation { continuation in
                AVAudioSession.sharedInstance().activate(options: []) { activated, error in
                    if let error {
                        Self.logger.error("Failed to activate AVAudioSession: \(error.localizedDescription, privacy: .public)")
                    }
                    continuation.resume(returning: activated)
                }
            }
        }
        return await withCheckedContinuation { continuation in
            queue.async {
                do {
                    try AVAudioSession.sharedInstance().setActive(true)
                    continuation.resume(returning: true)
                } catch {
                    Self.logger.error("Failed to activate AVAudioSession: \(error.localizedDescription, privacy: .public)")
                    continuation.resume(returning: false)
                }
            }
        }
    }
}

@MainActor
protocol AudioSessionManaging: AnyObject {
    var onShouldPause: (@MainActor () -> Void)? { get set }
    var onShouldResume: (@MainActor () -> Void)? { get set }
    var isCurrentlyPlaying: (@MainActor () -> Bool)? { get set }

    func configureForMedia(isVideo: Bool)
    func activateForPlayback(isVideo: Bool, completion: (@MainActor (Bool) -> Void)?)
    func handleInterruption(type: AVAudioSession.InterruptionType, options: AVAudioSession.InterruptionOptions)
    func handleRouteChange(reason: AVAudioSession.RouteChangeReason)
    func handleMediaServicesReset()
}

extension AudioSessionManaging {
    func activateForPlayback(isVideo: Bool) {
        activateForPlayback(isVideo: isVideo, completion: nil)
    }
}

@MainActor
final class AudioSessionService: AudioSessionManaging {
    private struct PendingActivation {
        let generation: UInt64
        let isVideo: Bool
        var completions: [@MainActor (Bool) -> Void]
    }

    var onShouldPause: (@MainActor () -> Void)?
    var onShouldResume: (@MainActor () -> Void)?
    var isCurrentlyPlaying: (@MainActor () -> Bool)?

    private let backend: any AudioSessionBackend
    private var interruptionObserver: (any NSObjectProtocol)?
    private var routeChangeObserver: (any NSObjectProtocol)?
    private var mediaResetObserver: (any NSObjectProtocol)?
    private var wasPlayingBeforeInterruption = false
    private var lastConfiguredIsVideo: Bool?
    private var desiredIsVideo: Bool?
    private var isSessionActive = false
    private var activationGeneration: UInt64 = 0
    private var pendingOperation: Task<Void, Never>?
    private var pendingActivation: PendingActivation?

    init(
        observeSystemNotifications: Bool = true,
        backend: any AudioSessionBackend = SystemAudioSessionBackend()
    ) {
        self.backend = backend
        if observeSystemNotifications {
            startObserving()
        }
    }

    isolated deinit {
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
        if let routeChangeObserver {
            NotificationCenter.default.removeObserver(routeChangeObserver)
        }
        if let mediaResetObserver {
            NotificationCenter.default.removeObserver(mediaResetObserver)
        }
    }

    func configureForMedia(isVideo: Bool) {
        if desiredIsVideo == isVideo && lastConfiguredIsVideo == isVideo && pendingOperation == nil {
            return
        }
        desiredIsVideo = isVideo
        enqueueOperation { [weak self] in
            guard let self else { return }
            guard self.desiredIsVideo == isVideo else { return }
            if self.lastConfiguredIsVideo != isVideo {
                let succeeded = await self.backend.setCategory(isVideo: isVideo)
                if succeeded, self.desiredIsVideo == isVideo {
                    self.lastConfiguredIsVideo = isVideo
                }
            }
        }
    }

    func activateForPlayback(isVideo: Bool, completion: (@MainActor (Bool) -> Void)?) {
        desiredIsVideo = isVideo

        if isSessionActive && lastConfiguredIsVideo == isVideo && pendingOperation == nil {
            completion?(true)
            return
        }

        if var inFlight = pendingActivation,
           inFlight.generation == activationGeneration,
           inFlight.isVideo == isVideo {
            if let completion {
                inFlight.completions.append(completion)
                pendingActivation = inFlight
            }
            return
        }

        // Supersede any stale pending activation for a different category/generation.
        if let stale = pendingActivation {
            pendingActivation = nil
            for callback in stale.completions {
                callback(false)
            }
        }

        activationGeneration &+= 1
        let generation = activationGeneration
        var callbacks: [@MainActor (Bool) -> Void] = []
        if let completion {
            callbacks.append(completion)
        }
        pendingActivation = PendingActivation(
            generation: generation,
            isVideo: isVideo,
            completions: callbacks
        )

        enqueueOperation { [weak self] in
            guard let self else { return }
            guard self.activationGeneration == generation else {
                self.resolvePendingActivation(generation: generation, succeeded: false)
                return
            }

            if self.lastConfiguredIsVideo != isVideo {
                let categoryOK = await self.backend.setCategory(isVideo: isVideo)
                guard self.activationGeneration == generation else {
                    self.resolvePendingActivation(generation: generation, succeeded: false)
                    return
                }
                if categoryOK {
                    self.lastConfiguredIsVideo = isVideo
                }
            }

            if self.isSessionActive {
                self.resolvePendingActivation(generation: generation, succeeded: true)
                return
            }

            let activated = await self.backend.activate()
            guard self.activationGeneration == generation else {
                self.resolvePendingActivation(generation: generation, succeeded: false)
                return
            }
            self.isSessionActive = activated
            self.resolvePendingActivation(generation: generation, succeeded: activated)
        }
    }

    func flushPendingOperations() async {
        while let pending = pendingOperation {
            await pending.value
            if pendingOperation == pending {
                pendingOperation = nil
                break
            }
        }
    }

    func handleInterruption(
        type: AVAudioSession.InterruptionType,
        options: AVAudioSession.InterruptionOptions
    ) {
        switch type {
        case .began:
            invalidateActivationState()
            let playing = isCurrentlyPlaying?() ?? false
            wasPlayingBeforeInterruption = playing
            if playing {
                onShouldPause?()
            }
        case .ended:
            let shouldResume = wasPlayingBeforeInterruption && options.contains(.shouldResume)
            wasPlayingBeforeInterruption = false
            if shouldResume {
                onShouldResume?()
            }
        @unknown default:
            break
        }
    }

    func handleRouteChange(reason: AVAudioSession.RouteChangeReason) {
        if reason == .oldDeviceUnavailable {
            wasPlayingBeforeInterruption = false
            onShouldPause?()
        }
    }

    func handleMediaServicesReset() {
        invalidateActivationState()
        let isVideo = desiredIsVideo ?? lastConfiguredIsVideo ?? false
        lastConfiguredIsVideo = nil
        desiredIsVideo = isVideo
        if isCurrentlyPlaying?() == true {
            activateForPlayback(isVideo: isVideo, completion: nil)
        } else {
            configureForMedia(isVideo: isVideo)
        }
    }

    private func invalidateActivationState() {
        activationGeneration &+= 1
        isSessionActive = false
        if let pending = pendingActivation {
            pendingActivation = nil
            for callback in pending.completions {
                callback(false)
            }
        }
    }

    private func resolvePendingActivation(generation: UInt64, succeeded: Bool) {
        guard let pending = pendingActivation, pending.generation == generation else { return }
        pendingActivation = nil
        for callback in pending.completions {
            callback(succeeded)
        }
    }

    private func enqueueOperation(_ operation: @escaping @MainActor () async -> Void) {
        let previous = pendingOperation
        var createdTask: Task<Void, Never>?
        let task = Task { @MainActor [weak self] in
            if let previous {
                await previous.value
            }
            await operation()
            if let self, let createdTask, self.pendingOperation == createdTask {
                self.pendingOperation = nil
            }
        }
        createdTask = task
        pendingOperation = task
    }

    private func startObserving() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            MainActor.assumeIsolated {
                guard let self,
                      let typeRaw,
                      let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
                    return
                }
                let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw ?? 0)
                self.handleInterruption(type: type, options: options)
            }
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let reasonRaw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            MainActor.assumeIsolated {
                guard let self,
                      let reasonRaw,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else {
                    return
                }
                self.handleRouteChange(reason: reason)
            }
        }

        mediaResetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleMediaServicesReset()
            }
        }
    }
}
