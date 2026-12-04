import AVFoundation
import Foundation
import Observation
import os
import UIKit

@MainActor
@Observable
final class PlaybackController {
    let player: AVPlayer
    let levelMeter: AudioLevelMeter

    /// Snapshot of the currently loaded item. Live playback progress lives on `position`
    /// rather than `currentItem.position` so periodic saves do not invalidate track-level UI observers.
    private(set) var currentItem: MediaItemRecord?
    private(set) var isPlaying: Bool = false
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var rate: Double

    var onItemLoaded: (@MainActor (Bool) -> Void)?
    var onBeforePlay: (@MainActor (Bool, @escaping @MainActor (Bool) -> Void) -> Void)?
    var onPlaybackStateChanged: (@MainActor () -> Void)?
    var onItemMetadataChanged: (@MainActor (UUID, Double?, Bool?, Date?) -> Void)?

    /// Tracks playback intent even if AVPlayer's `timeControlStatus` flips to `.paused`
    /// just before `AVAudioSession.interruptionNotification` arrives.
    var wantsPlayback: Bool {
        isPlaying || wantsAutoplay
    }

    private let dataActor: LibraryDataActor
    private let fileStore: any FileStoreProtocol
    private let settings: SettingsStore
    private let clock: any ClockProtocol
    private let queueStore: QueueStore

    private var timeObserverToken: Any?
    private var endObserverToken: (any NSObjectProtocol)?
    private var timeControlObservation: NSKeyValueObservation?
    private var isScrubbing: Bool = false
    private var isSeeking: Bool = false
    private var wantsAutoplay: Bool = false
    private var lastSavedAt: Date?
    private var activeLoadToken: UInt64 = 0
    private var activeSeekToken: UInt64 = 0
    private var activePlayToken: UInt64 = 0
    private var pendingPersistTask: Task<Void, Never>?
    private var pendingSkipSeekTask: Task<Void, Never>?
    private var pendingSkipTarget: Double?
    private var tapToPlaySignpost: OSSignpostIntervalState?
    private var seekSignpost: OSSignpostIntervalState?

    init(
        dataActor: LibraryDataActor,
        fileStore: any FileStoreProtocol,
        settings: SettingsStore,
        clock: any ClockProtocol,
        queueStore: QueueStore,
        player: AVPlayer = AVPlayer(),
        levelMeter: AudioLevelMeter = AudioLevelMeter()
    ) {
        self.dataActor = dataActor
        self.fileStore = fileStore
        self.settings = settings
        self.clock = clock
        self.queueStore = queueStore
        self.player = player
        self.levelMeter = levelMeter
        self.rate = settings.playbackSpeed

        self.player.defaultRate = Float(self.rate)
        self.player.actionAtItemEnd = .pause
        self.player.allowsExternalPlayback = true
        setupObservers()
    }

    isolated deinit {
        pendingSkipSeekTask?.cancel()
        endTapToPlaySignpostIfNeeded()
        endSeekSignpostIfNeeded()
        if let timeObserverToken {
            player.removeTimeObserver(timeObserverToken)
        }
        if let endObserverToken {
            NotificationCenter.default.removeObserver(endObserverToken)
        }
        timeControlObservation?.invalidate()
    }

    var remainingDuration: Double {
        max(0, duration - position)
    }

    // MARK: - Loading & Transport

    func loadAndPlay(_ item: MediaItemRecord) {
        load(item, autoplay: true)
    }

    func load(_ item: MediaItemRecord, autoplay: Bool, savePrevious: Bool = true) {
        if savePrevious, let previous = currentItem, previous.id != item.id {
            persistCurrentPosition(force: true)
        }

        activeLoadToken &+= 1
        activeSeekToken &+= 1
        activePlayToken &+= 1
        cancelPendingSkipSeek()
        endTapToPlaySignpostIfNeeded()
        endSeekSignpostIfNeeded()
        if autoplay {
            tapToPlaySignpost = PerformanceSignposts.begin(PerformanceSignposts.tapToPlay)
        }
        let loadToken = activeLoadToken
        let seekToken = activeSeekToken

        // Always pause before replacing so audio from the previous rate doesn't bleed or play when autoplay == false.
        player.pause()
        isPlaying = false
        isScrubbing = false
        wantsAutoplay = autoplay

        let mediaURL = fileStore.mediaURL(forRelativePath: item.relativePath)
        let playerItem = AVPlayerItem(url: mediaURL)
        playerItem.audioTimePitchAlgorithm = .timeDomain

        currentItem = item
        duration = item.duration
        let startPosition = (item.isPlayed || item.position <= 0) ? 0 : min(item.position, max(item.duration, 0))
        position = startPosition
        lastSavedAt = clock.now()
        settings.nowPlayingItemID = item.id

        player.defaultRate = Float(rate)
        player.replaceCurrentItem(with: playerItem)
        levelMeter.attach(to: playerItem)
        onItemLoaded?(item.isVideo)

        if startPosition > 0 {
            isSeeking = true
            let target = CMTime(seconds: startPosition, preferredTimescale: 600)
            // Allow rewind-only tolerance on video resume so playback never skips ahead past dialogue.
            let toleranceBefore = item.isVideo ? CMTime(seconds: 0.5, preferredTimescale: 600) : .zero
            player.seek(to: target, toleranceBefore: toleranceBefore, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.activeLoadToken == loadToken,
                          self.activeSeekToken == seekToken else {
                        return
                    }
                    self.isSeeking = false
                    if self.wantsAutoplay {
                        self.play()
                    } else {
                        self.onPlaybackStateChanged?()
                    }
                }
            }
        } else {
            isSeeking = false
            if autoplay {
                play()
            } else {
                onPlaybackStateChanged?()
            }
        }
    }

    func restoreLastPlayedItem(from libraryItems: [MediaItemRecord]) {
        guard currentItem == nil,
              let savedID = settings.nowPlayingItemID,
              let item = libraryItems.first(where: { $0.id == savedID && $0.importState == .ready }) else {
            return
        }
        load(item, autoplay: false, savePrevious: false)
    }

    func play() {
        guard let item = currentItem else { return }
        flushPendingSkipSeekIfNeeded()
        if tapToPlaySignpost == nil && player.timeControlStatus != .playing {
            tapToPlaySignpost = PerformanceSignposts.begin(PerformanceSignposts.tapToPlay)
        }
        wantsAutoplay = true
        activePlayToken &+= 1
        let loadToken = activeLoadToken
        let playToken = activePlayToken

        let startPlayback: @MainActor (Bool) -> Void = { [weak self] activated in
            guard let self,
                  self.activeLoadToken == loadToken,
                  self.activePlayToken == playToken,
                  self.wantsAutoplay,
                  let currentItem = self.currentItem,
                  currentItem.id == item.id else {
                return
            }
            guard activated else {
                self.endTapToPlaySignpostIfNeeded()
                self.wantsAutoplay = false
                self.isPlaying = false
                self.onPlaybackStateChanged?()
                return
            }
            // If current item was marked played / parked at EOF, seek to zero before starting.
            if currentItem.isPlayed && self.position <= 0 {
                self.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            }
            let playedAt = self.clock.now()
            self.currentItem = currentItem.with(lastPlayedAt: playedAt)
            self.recordLastPlayed(id: currentItem.id, playedAt: playedAt)
            self.player.defaultRate = Float(self.rate)
            self.player.playImmediately(atRate: Float(self.rate))
            self.isPlaying = true
            self.onPlaybackStateChanged?()
        }

        if let onBeforePlay {
            onBeforePlay(item.isVideo, startPlayback)
        } else {
            startPlayback(true)
        }
    }

    func flushPendingPersistence() async {
        while let pending = pendingPersistTask {
            await pending.value
            if pendingPersistTask == pending {
                pendingPersistTask = nil
                break
            }
        }
    }

    @discardableResult
    private func enqueuePersistence(
        useBackgroundTask: Bool = false,
        operation: @Sendable @escaping (LibraryDataActor) async throws -> Void,
        onCommitted: (@MainActor () -> Void)? = nil
    ) -> Task<Void, Never> {
        let dataActor = self.dataActor
        let bgToken = useBackgroundTask ? BackgroundTaskToken(name: "SaveResumePosition") : nil
        let previousTask = pendingPersistTask
        let task = Task {
            if let previousTask {
                await previousTask.value
            }
            do {
                try await operation(dataActor)
                if let onCommitted {
                    await MainActor.run {
                        onCommitted()
                    }
                }
            } catch {
                // Keep in-memory state aligned with SQLite on persistence failure.
            }
            bgToken?.end()
        }
        pendingPersistTask = task
        return task
    }

    private func recordLastPlayed(id: UUID, playedAt: Date) {
        enqueuePersistence(
            operation: { dataActor in
                try await dataActor.recordLastPlayed(id: id, playedAt: playedAt)
            },
            onCommitted: { [weak self] in
                self?.onItemMetadataChanged?(id, nil, nil, playedAt)
            }
        )
    }

    func pause() {
        activePlayToken &+= 1
        endTapToPlaySignpostIfNeeded()
        wantsAutoplay = false
        syncPositionFromPlayer()
        player.pause()
        isPlaying = false
        if pendingSkipTarget != nil {
            flushPendingSkipSeekIfNeeded()
        } else {
            persistCurrentPosition(force: true)
            onPlaybackStateChanged?()
        }
    }

    func togglePlayPause() {
        if wantsPlayback {
            pause()
        } else {
            play()
        }
    }

    func stopAndClear() {
        activeLoadToken &+= 1
        activeSeekToken &+= 1
        activePlayToken &+= 1
        cancelPendingSkipSeek()
        endTapToPlaySignpostIfNeeded()
        endSeekSignpostIfNeeded()
        wantsAutoplay = false
        isScrubbing = false
        isSeeking = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        levelMeter.detach()
        currentItem = nil
        isPlaying = false
        position = 0
        duration = 0
        lastSavedAt = nil
        settings.nowPlayingItemID = nil
        onPlaybackStateChanged?()
    }

    /// Marks the currently loaded item played or unplayed atomically without racing `pause()` persistence.
    func setCurrentItemPlayed(_ isPlayed: Bool) async {
        guard let item = currentItem else { return }
        let loadToken = activeLoadToken

        if isPlayed {
            cancelPendingSkipSeek()
            activeSeekToken &+= 1
            isSeeking = false
            endSeekSignpostIfNeeded()
            endTapToPlaySignpostIfNeeded()
            wantsAutoplay = false
            player.pause()
            isPlaying = false
        }

        // Wait for any earlier background persist to finish so it cannot clobber our explicit played state.
        await flushPendingPersistence()
        guard activeLoadToken == loadToken,
              let latestItem = currentItem,
              latestItem.id == item.id else { return }

        if isPlayed {
            position = 0
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
        }

        let persistedPosition = isPlayed ? 0 : position
        let updatedItem = latestItem.with(
            duration: duration > 0 ? duration : latestItem.duration,
            position: persistedPosition,
            isPlayed: isPlayed
        )
        currentItem = updatedItem
        lastSavedAt = clock.now()

        let itemID = latestItem.id
        let persistTask = enqueuePersistence(
            operation: { dataActor in
                try await dataActor.updatePlaybackProgress(id: itemID, position: persistedPosition, isPlayed: isPlayed)
            },
            onCommitted: { [weak self] in
                self?.onItemMetadataChanged?(itemID, persistedPosition, isPlayed, nil)
            }
        )
        await persistTask.value
        onPlaybackStateChanged?()
    }

    // MARK: - Skip & Scrubbing

    func skipBackward(seconds: Double = 15) {
        coalesceSkip(to: position - seconds)
    }

    func skipForward(seconds: Double = 30) {
        coalesceSkip(to: position + seconds)
    }

    private func coalesceSkip(to targetSeconds: Double) {
        guard currentItem != nil else { return }
        let clamped = clampPosition(targetSeconds)
        position = clamped
        pendingSkipTarget = clamped
        activeSeekToken &+= 1
        endSeekSignpostIfNeeded()
        isSeeking = true

        pendingSkipSeekTask?.cancel()
        let loadToken = activeLoadToken
        pendingSkipSeekTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let self, self.activeLoadToken == loadToken else { return }
            self.flushPendingSkipSeekIfNeeded()
        }
    }

    private func flushPendingSkipSeekIfNeeded() {
        pendingSkipSeekTask?.cancel()
        pendingSkipSeekTask = nil
        guard let target = pendingSkipTarget else { return }
        pendingSkipTarget = nil
        seek(to: target)
    }

    private func cancelPendingSkipSeek() {
        pendingSkipSeekTask?.cancel()
        pendingSkipSeekTask = nil
        if pendingSkipTarget != nil {
            pendingSkipTarget = nil
            activeSeekToken &+= 1
            isSeeking = false
        }
    }

    func seek(to targetSeconds: Double) {
        guard let item = currentItem else { return }
        cancelPendingSkipSeek()
        let clamped = clampPosition(targetSeconds)
        position = clamped

        activeSeekToken &+= 1
        let seekToken = activeSeekToken
        let loadToken = activeLoadToken
        isSeeking = true

        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
        let tolerance = item.isVideo ? CMTime(seconds: 0.5, preferredTimescale: 600) : .zero
        endSeekSignpostIfNeeded()
        seekSignpost = PerformanceSignposts.begin(PerformanceSignposts.playbackSeek)
        onPlaybackStateChanged?()
        player.seek(to: cmTime, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self,
                      self.activeLoadToken == loadToken,
                      self.activeSeekToken == seekToken else {
                    return
                }
                self.endSeekSignpostIfNeeded()
                self.isSeeking = false
                if finished {
                    self.persistCurrentPosition(force: true)
                } else {
                    self.syncPositionFromPlayer()
                }
                self.onPlaybackStateChanged?()
            }
        }
    }

    func beginScrubbing() {
        cancelPendingSkipSeek()
        isScrubbing = true
        activeSeekToken &+= 1
        endSeekSignpostIfNeeded()
        isSeeking = false
    }

    func previewScrub(to seconds: Double) {
        position = clampPosition(seconds)
    }

    func endScrubbing(at seconds: Double) {
        cancelPendingSkipSeek()
        guard let item = currentItem else {
            isScrubbing = false
            return
        }
        let clamped = clampPosition(seconds)
        position = clamped

        activeSeekToken &+= 1
        let seekToken = activeSeekToken
        let loadToken = activeLoadToken
        isSeeking = true

        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
        let tolerance = item.isVideo ? CMTime(seconds: 0.5, preferredTimescale: 600) : .zero
        endSeekSignpostIfNeeded()
        seekSignpost = PerformanceSignposts.begin(PerformanceSignposts.playbackSeek)
        onPlaybackStateChanged?()
        player.seek(to: cmTime, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self,
                      self.activeLoadToken == loadToken,
                      self.activeSeekToken == seekToken else {
                    return
                }
                self.endSeekSignpostIfNeeded()
                self.isScrubbing = false
                self.isSeeking = false
                if finished {
                    self.persistCurrentPosition(force: true)
                } else {
                    self.syncPositionFromPlayer()
                }
                self.onPlaybackStateChanged?()
            }
        }
    }

    // MARK: - Speed

    func setSpeed(_ newSpeed: Double) {
        syncPositionFromPlayer()
        let clamped = SettingsStore.clampSpeed(newSpeed)
        rate = clamped
        settings.playbackSpeed = clamped
        player.defaultRate = Float(clamped)
        if isPlaying {
            player.rate = Float(clamped)
        }
        onPlaybackStateChanged?()
    }

    // MARK: - Lifecycle & Persistence

    func handleItemDeleted(id: UUID) {
        if currentItem?.id == id {
            stopAndClear()
        }
    }

    func handleBackgroundTransition() {
        flushPendingSkipSeekIfNeeded()
        persistCurrentPosition(force: true, useBackgroundTask: true)
    }

    func persistCurrentPosition(force: Bool, useBackgroundTask: Bool = false) {
        guard let item = currentItem else { return }
        let now = clock.now()
        if !force && !ResumePolicy.shouldSavePeriodically(lastSavedAt: lastSavedAt, now: now) {
            return
        }
        lastSavedAt = now

        let state = ResumePolicy.persistedState(position: position, duration: duration)
        let effectiveDuration = duration > 0 ? duration : item.duration
        if state.isPlayed != item.isPlayed || abs(effectiveDuration - item.duration) > 0.25 {
            currentItem = item.with(
                duration: effectiveDuration,
                position: state.position,
                isPlayed: state.isPlayed
            )
        }

        let itemID = item.id
        enqueuePersistence(
            useBackgroundTask: useBackgroundTask,
            operation: { dataActor in
                try await dataActor.updatePlaybackProgress(id: itemID, position: state.position, isPlayed: state.isPlayed)
            },
            onCommitted: { [weak self] in
                self?.onItemMetadataChanged?(itemID, state.position, state.isPlayed, nil)
            }
        )
    }

    /// Exposed internally for deterministic autoplay/end-of-item unit testing.
    func handleItemDidPlayToEnd() async {
        guard let finished = currentItem else { return }
        let loadToken = activeLoadToken

        cancelPendingSkipSeek()
        activeSeekToken &+= 1
        isSeeking = false
        endTapToPlaySignpostIfNeeded()
        endSeekSignpostIfNeeded()
        wantsAutoplay = false
        isPlaying = false
        position = 0
        lastSavedAt = clock.now()

        await flushPendingPersistence()
        guard activeLoadToken == loadToken, !wantsAutoplay else { return }

        let finishedID = finished.id
        let persistTask = enqueuePersistence(
            operation: { dataActor in
                try await dataActor.updatePlaybackProgress(id: finishedID, position: 0, isPlayed: true)
            },
            onCommitted: { [weak self] in
                self?.onItemMetadataChanged?(finishedID, 0, true, nil)
            }
        )
        await persistTask.value
        guard activeLoadToken == loadToken, !wantsAutoplay else { return }

        let nextItem = await queueStore.popNext()
        guard activeLoadToken == loadToken, !wantsAutoplay else { return }

        if let nextItem {
            // Do not call persistCurrentPosition on `finished`, which is already saved as played.
            load(nextItem, autoplay: true, savePrevious: false)
        } else {
            // Rewind AVPlayer away from EOF so tapping Play immediately replays from 0:00.
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
            let latest = (currentItem?.id == finishedID ? currentItem : nil) ?? finished
            currentItem = latest.with(
                duration: duration > 0 ? duration : latest.duration,
                position: 0,
                isPlayed: true
            )
            onPlaybackStateChanged?()
        }
    }

    // MARK: - Private Observers

    private func setupObservers() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                self?.handlePeriodicTime(time)
            }
        }

        endObserverToken = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let finishedID = (notification.object as? AVPlayerItem).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self,
                      let finishedID,
                      let activeItem = self.player.currentItem,
                      ObjectIdentifier(activeItem) == finishedID else {
                    return
                }
                Task { @MainActor [weak self] in
                    await self?.handleItemDidPlayToEnd()
                }
            }
        }

        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let status = player.timeControlStatus
                if status == .playing {
                    self.endTapToPlaySignpostIfNeeded()
                    self.isPlaying = true
                    self.syncPositionFromPlayer()
                    self.onPlaybackStateChanged?()
                } else if status == .paused && self.isPlaying {
                    self.isPlaying = false
                    self.syncPositionFromPlayer()
                    self.onPlaybackStateChanged?()
                }
            }
        }
    }

    private func handlePeriodicTime(_ time: CMTime) {
        guard currentItem != nil else { return }

        var durationChanged = false
        if let playerItem = player.currentItem {
            let itemDuration = CMTimeGetSeconds(playerItem.duration)
            if itemDuration.isFinite && itemDuration > 0 && abs(itemDuration - duration) > 0.25 {
                duration = itemDuration
                durationChanged = true
            }
        }

        guard !isScrubbing && !isSeeking else {
            if durationChanged {
                onPlaybackStateChanged?()
            }
            return
        }
        let seconds = CMTimeGetSeconds(time)
        if seconds.isFinite && seconds >= 0 {
            position = clampPosition(seconds)
            if isPlaying {
                persistCurrentPosition(force: false)
            }
        }
        if durationChanged {
            onPlaybackStateChanged?()
        }
    }

    private func syncPositionFromPlayer() {
        guard currentItem != nil, !isScrubbing, !isSeeking else { return }
        let seconds = CMTimeGetSeconds(player.currentTime())
        if seconds.isFinite && seconds >= 0 {
            position = clampPosition(seconds)
        }
    }

    private func endTapToPlaySignpostIfNeeded() {
        if let state = tapToPlaySignpost {
            PerformanceSignposts.end(PerformanceSignposts.tapToPlay, state)
            tapToPlaySignpost = nil
        }
    }

    private func endSeekSignpostIfNeeded() {
        if let state = seekSignpost {
            PerformanceSignposts.end(PerformanceSignposts.playbackSeek, state)
            seekSignpost = nil
        }
    }

    private func clampPosition(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return 0 }
        if duration > 0 {
            return min(max(seconds, 0), duration)
        }
        return max(seconds, 0)
    }
}

@MainActor
private final class BackgroundTaskToken {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    init(name: String) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            Task { @MainActor [weak self] in
                self?.end()
            }
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        let id = identifier
        identifier = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }
}
