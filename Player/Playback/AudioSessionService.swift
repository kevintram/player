import AVFoundation
import Dispatch
import Foundation
import os

protocol AudioSessionBackend: Sendable {
    func setCategory(isVideo: Bool) async -> Bool
    func activate() async -> Bool
}

/// Runs synchronous `AVAudioSession` XPC calls on a dedicated serial queue so they never block
/// the main thread or Swift's cooperative thread pool.
private actor SystemAudioSessionBackend: AudioSessionBackend {
    private static let logger = Logger(subsystem: "com.kevintram.player", category: "AudioSession")
    private let executor = DispatchSerialQueue(label: "com.kevintram.player.audiosession", qos: .userInitiated)

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        executor.asUnownedSerialExecutor()
    }

    func setCategory(isVideo: Bool) async -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            if isVideo {
                // Video requires `.default` policy; `.longFormAudio` disables AVPictureInPictureController.
                try session.setCategory(.playback, mode: .moviePlayback, policy: .default, options: [])
            } else {
                try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            }
            return true
        } catch {
            Self.logger.error("Failed to set AVAudioSession category (isVideo=\(isVideo)): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    func activate() async -> Bool {
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            return true
        } catch {
            Self.logger.error("Failed to activate AVAudioSession: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}

@MainActor
protocol AudioSessionManaging: AnyObject {
    var onShouldPause: (@MainActor () -> Void)? { get set }
    var onShouldResume: (@MainActor () -> Void)? { get set }
    var isCurrentlyPlaying: (@MainActor () -> Bool)? { get set }

    func configureForMedia(isVideo: Bool) async
    func activateForPlayback(isVideo: Bool) async -> Bool
    func handleInterruption(type: AVAudioSession.InterruptionType, options: AVAudioSession.InterruptionOptions)
    func handleRouteChange(reason: AVAudioSession.RouteChangeReason)
    func handleMediaServicesReset()
}

@MainActor
final class AudioSessionService: AudioSessionManaging {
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
    private var lastOperation: Task<Void, Never>?
    private var lastOperationID: UInt64 = 0
    private var inFlightActivation: (generation: UInt64, isVideo: Bool, task: Task<Bool, Never>)?
    private var resetTask: Task<Void, Never>?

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
        inFlightActivation?.task.cancel()
        resetTask?.cancel()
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

    func configureForMedia(isVideo: Bool) async {
        desiredIsVideo = isVideo
        if lastConfiguredIsVideo == isVideo && lastOperation == nil {
            return
        }
        let previous = lastOperation
        lastOperationID &+= 1
        let opID = lastOperationID
        let task = Task<Void, Never> { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            defer {
                if self.lastOperationID == opID {
                    self.lastOperation = nil
                }
            }
            guard self.desiredIsVideo == isVideo, self.lastConfiguredIsVideo != isVideo else { return }
            let succeeded = await self.backend.setCategory(isVideo: isVideo)
            if succeeded, self.desiredIsVideo == isVideo {
                self.lastConfiguredIsVideo = isVideo
            }
        }
        lastOperation = task
        await task.value
    }

    func activateForPlayback(isVideo: Bool) async -> Bool {
        desiredIsVideo = isVideo

        if isSessionActive && lastConfiguredIsVideo == isVideo && lastOperation == nil && inFlightActivation == nil {
            return true
        }

        if let existing = inFlightActivation,
           existing.generation == activationGeneration,
           existing.isVideo == isVideo {
            return await existing.task.value
        }

        inFlightActivation?.task.cancel()
        activationGeneration &+= 1
        let generation = activationGeneration
        let previous = lastOperation
        lastOperationID &+= 1
        let opID = lastOperationID

        let task = Task<Bool, Never> { @MainActor [weak self] in
            await previous?.value
            guard let self else { return false }
            defer {
                if self.inFlightActivation?.generation == generation {
                    self.inFlightActivation = nil
                }
                if self.lastOperationID == opID {
                    self.lastOperation = nil
                }
            }

            guard self.activationGeneration == generation, !Task.isCancelled else { return false }

            if self.lastConfiguredIsVideo != isVideo {
                let categoryOK = await self.backend.setCategory(isVideo: isVideo)
                guard self.activationGeneration == generation, !Task.isCancelled else { return false }
                if categoryOK {
                    self.lastConfiguredIsVideo = isVideo
                }
            }

            if self.isSessionActive {
                return true
            }

            let activated = await self.backend.activate()
            guard self.activationGeneration == generation, !Task.isCancelled else { return false }
            self.isSessionActive = activated
            return activated
        }

        inFlightActivation = (generation: generation, isVideo: isVideo, task: task)
        lastOperation = Task { _ = await task.value }
        return await task.value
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
        resetTask?.cancel()
        let shouldActivate = isCurrentlyPlaying?() == true
        resetTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if shouldActivate {
                _ = await self.activateForPlayback(isVideo: isVideo)
            } else {
                await self.configureForMedia(isVideo: isVideo)
            }
        }
    }

    func flushPendingOperations() async {
        await lastOperation?.value
        await inFlightActivation?.task.value
        await resetTask?.value
    }

    private func invalidateActivationState() {
        activationGeneration &+= 1
        isSessionActive = false
        inFlightActivation?.task.cancel()
        inFlightActivation = nil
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
