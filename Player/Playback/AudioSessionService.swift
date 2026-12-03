import AVFoundation
import Foundation

@MainActor
protocol AudioSessionManaging: AnyObject {
    var onShouldPause: (@MainActor () -> Void)? { get set }
    var onShouldResume: (@MainActor () -> Void)? { get set }
    var isCurrentlyPlaying: (@MainActor () -> Bool)? { get set }

    func configureForMedia(isVideo: Bool)
    func activateForPlayback(isVideo: Bool)
    func handleInterruption(type: AVAudioSession.InterruptionType, options: AVAudioSession.InterruptionOptions)
    func handleRouteChange(reason: AVAudioSession.RouteChangeReason)
    func handleMediaServicesReset()
}

@MainActor
final class AudioSessionService: AudioSessionManaging {
    var onShouldPause: (@MainActor () -> Void)?
    var onShouldResume: (@MainActor () -> Void)?
    var isCurrentlyPlaying: (@MainActor () -> Bool)?

    private var interruptionObserver: (any NSObjectProtocol)?
    private var routeChangeObserver: (any NSObjectProtocol)?
    private var mediaResetObserver: (any NSObjectProtocol)?
    private var wasPlayingBeforeInterruption = false
    private var lastConfiguredIsVideo: Bool?
    private var isSessionActive = false

    init(observeSystemNotifications: Bool = true) {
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
        guard lastConfiguredIsVideo != isVideo else { return }
        applyCategory(isVideo: isVideo)
    }

    func activateForPlayback(isVideo: Bool) {
        if lastConfiguredIsVideo != isVideo {
            applyCategory(isVideo: isVideo)
        }
        guard !isSessionActive else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            isSessionActive = true
        } catch {
            // Best effort; playback still proceeds on simulator/restricted routes.
        }
    }

    func handleInterruption(
        type: AVAudioSession.InterruptionType,
        options: AVAudioSession.InterruptionOptions
    ) {
        switch type {
        case .began:
            isSessionActive = false
            let playing = isCurrentlyPlaying?() ?? false
            wasPlayingBeforeInterruption = playing
            if playing {
                onShouldPause?()
            }
        case .ended:
            let shouldResume = wasPlayingBeforeInterruption && options.contains(.shouldResume)
            wasPlayingBeforeInterruption = false
            if shouldResume {
                activateForPlayback(isVideo: lastConfiguredIsVideo ?? false)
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
        isSessionActive = false
        let isVideo = lastConfiguredIsVideo ?? false
        lastConfiguredIsVideo = nil
        applyCategory(isVideo: isVideo)
        if isCurrentlyPlaying?() == true {
            activateForPlayback(isVideo: isVideo)
        }
    }

    private func applyCategory(isVideo: Bool) {
        let session = AVAudioSession.sharedInstance()
        do {
            if isVideo {
                // Video requires `.default` policy; `.longFormAudio` disables AVPictureInPictureController.
                try session.setCategory(.playback, mode: .moviePlayback, policy: .default, options: [])
            } else {
                try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            }
            lastConfiguredIsVideo = isVideo
        } catch {
            // Best effort; keep previous state if simulator rejects configuration.
        }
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
