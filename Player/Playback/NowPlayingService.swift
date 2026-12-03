import Foundation
import MediaPlayer
import UIKit

@MainActor
protocol NowPlayingManaging: AnyObject {
    func bind(to playbackController: PlaybackController)
    func update(
        item: MediaItemRecord?,
        isPlaying: Bool,
        position: Double,
        duration: Double,
        rate: Double
    )
}

@MainActor
final class NowPlayingService: NowPlayingManaging {
    private let artworkLoader: ArtworkLoader
    private weak var playbackController: PlaybackController?

    private var commandTokens: [(MPRemoteCommand, Any)] = []
    private var cachedArtworkFile: String?
    private var cachedMediaArtwork: MPMediaItemArtwork?
    private var artworkLoadTask: Task<Void, Never>?

    init(artworkLoader: ArtworkLoader) {
        self.artworkLoader = artworkLoader
    }

    isolated deinit {
        artworkLoadTask?.cancel()
        for (command, token) in commandTokens {
            command.removeTarget(token)
        }
    }

    func bind(to playbackController: PlaybackController) {
        self.playbackController = playbackController
        configureRemoteCommands()
    }

    func update(
        item: MediaItemRecord?,
        isPlaying: Bool,
        position: Double,
        duration: Double,
        rate: Double
    ) {
        let center = MPNowPlayingInfoCenter.default()
        guard let item else {
            artworkLoadTask?.cancel()
            cachedArtworkFile = nil
            cachedMediaArtwork = nil
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.title,
            MPMediaItemPropertyPlaybackDuration: max(0, duration),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, position),
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? rate : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: rate,
            MPNowPlayingInfoPropertyMediaType: item.isVideo
                ? MPNowPlayingInfoMediaType.video.rawValue
                : MPNowPlayingInfoMediaType.audio.rawValue
        ]

        if let artworkFile = item.artworkFile {
            if cachedArtworkFile == artworkFile, let cachedMediaArtwork {
                info[MPMediaItemPropertyArtwork] = cachedMediaArtwork
            } else if let cachedImage = artworkLoader.cachedImage(for: artworkFile) {
                artworkLoadTask?.cancel()
                let artwork = Self.makeMediaArtwork(from: cachedImage)
                cachedArtworkFile = artworkFile
                cachedMediaArtwork = artwork
                info[MPMediaItemPropertyArtwork] = artwork
            } else if cachedArtworkFile != artworkFile {
                loadArtworkAsync(filename: artworkFile, itemID: item.id)
            }
        } else {
            cachedArtworkFile = nil
            cachedMediaArtwork = nil
            artworkLoadTask?.cancel()
        }

        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }

    private func loadArtworkAsync(filename: String, itemID: UUID) {
        artworkLoadTask?.cancel()
        cachedArtworkFile = filename
        cachedMediaArtwork = nil

        artworkLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let image = await self.artworkLoader.loadImage(for: filename)
            guard !Task.isCancelled,
                  self.cachedArtworkFile == filename,
                  let controller = self.playbackController,
                  let currentItem = controller.currentItem,
                  currentItem.id == itemID,
                  let image else {
                return
            }
            self.cachedMediaArtwork = Self.makeMediaArtwork(from: image)
            // Rebuild Now Playing with fresh live elapsed time/rate rather than reusing stale info.
            self.update(
                item: currentItem,
                isPlaying: controller.isPlaying,
                position: controller.position,
                duration: controller.duration,
                rate: controller.rate
            )
        }
    }

    private nonisolated static func makeMediaArtwork(from image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
    }

    private func configureRemoteCommands() {
        for (command, token) in commandTokens {
            command.removeTarget(token)
        }
        commandTokens.removeAll()

        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        commandTokens.append((center.playCommand, center.playCommand.addTarget { [weak self] _ in
            Self.runCommand {
                guard let controller = self?.playbackController, controller.currentItem != nil else {
                    return .noActionableNowPlayingItem
                }
                controller.play()
                return .success
            }
        }))

        center.pauseCommand.isEnabled = true
        commandTokens.append((center.pauseCommand, center.pauseCommand.addTarget { [weak self] _ in
            Self.runCommand {
                guard let controller = self?.playbackController, controller.currentItem != nil else {
                    return .noActionableNowPlayingItem
                }
                controller.pause()
                return .success
            }
        }))

        center.togglePlayPauseCommand.isEnabled = true
        commandTokens.append((center.togglePlayPauseCommand, center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Self.runCommand {
                guard let controller = self?.playbackController, controller.currentItem != nil else {
                    return .noActionableNowPlayingItem
                }
                controller.togglePlayPause()
                return .success
            }
        }))

        center.skipBackwardCommand.isEnabled = true
        center.skipBackwardCommand.preferredIntervals = [15]
        commandTokens.append((center.skipBackwardCommand, center.skipBackwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15
            return Self.runCommand {
                guard let controller = self?.playbackController, controller.currentItem != nil else {
                    return .noActionableNowPlayingItem
                }
                controller.skipBackward(seconds: interval)
                return .success
            }
        }))

        center.skipForwardCommand.isEnabled = true
        center.skipForwardCommand.preferredIntervals = [30]
        commandTokens.append((center.skipForwardCommand, center.skipForwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 30
            return Self.runCommand {
                guard let controller = self?.playbackController, controller.currentItem != nil else {
                    return .noActionableNowPlayingItem
                }
                controller.skipForward(seconds: interval)
                return .success
            }
        }))

        center.changePlaybackPositionCommand.isEnabled = true
        commandTokens.append((center.changePlaybackPositionCommand, center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let target = positionEvent.positionTime
            return Self.runCommand {
                guard let controller = self?.playbackController, controller.currentItem != nil else {
                    return .noActionableNowPlayingItem
                }
                controller.seek(to: target)
                return .success
            }
        }))

        center.changePlaybackRateCommand.isEnabled = true
        center.changePlaybackRateCommand.supportedPlaybackRates = [0.5, 0.8, 1.0, 1.3, 1.5, 1.8, 2.0, 2.5, 3.0]
        commandTokens.append((center.changePlaybackRateCommand, center.changePlaybackRateCommand.addTarget { [weak self] event in
            guard let rateEvent = event as? MPChangePlaybackRateCommandEvent else {
                return .commandFailed
            }
            let newRate = Double(rateEvent.playbackRate)
            return Self.runCommand {
                guard let controller = self?.playbackController else {
                    return .commandFailed
                }
                controller.setSpeed(newRate)
                return .success
            }
        }))
    }

    /// Safely bridges MPRemoteCommand callbacks (which MediaPlayer may invoke on arbitrary queues) onto MainActor.
    private nonisolated static func runCommand(
        _ action: @escaping @MainActor () -> MPRemoteCommandHandlerStatus
    ) -> MPRemoteCommandHandlerStatus {
        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                action()
            }
        }
        Task { @MainActor in
            _ = action()
        }
        return .success
    }
}
