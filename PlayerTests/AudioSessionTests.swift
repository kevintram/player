import AVFoundation
import MediaPlayer
import Testing
import UIKit
@testable import Player

private actor FakeAudioSessionBackend: AudioSessionBackend {
    enum Event: Equatable {
        case setCategory(isVideo: Bool)
        case activate
    }

    private(set) var events: [Event] = []
    private(set) var activateCallCount = 0
    private var activateResults: [Bool]
    private var suspendNextCategory = false
    private var categoryContinuation: CheckedContinuation<Bool, Never>?
    private var suspendNextActivate = false
    private var activateContinuation: CheckedContinuation<Bool, Never>?

    init(activateResults: [Bool] = [true]) {
        self.activateResults = activateResults
    }

    func holdNextCategory() {
        suspendNextCategory = true
    }

    func releaseHeldCategory(result: Bool = true) {
        let cont = categoryContinuation
        categoryContinuation = nil
        cont?.resume(returning: result)
    }

    func holdNextActivate() {
        suspendNextActivate = true
    }

    func releaseHeldActivate(result: Bool = true) {
        let cont = activateContinuation
        activateContinuation = nil
        cont?.resume(returning: result)
    }

    func waitForHeldCategory() async {
        while categoryContinuation == nil {
            await Task.yield()
        }
    }

    func waitForHeldActivate() async {
        while activateContinuation == nil {
            await Task.yield()
        }
    }

    func setCategory(isVideo: Bool) async -> Bool {
        events.append(.setCategory(isVideo: isVideo))
        if suspendNextCategory {
            suspendNextCategory = false
            return await withCheckedContinuation { continuation in
                categoryContinuation = continuation
            }
        }
        return true
    }

    func activate() async -> Bool {
        activateCallCount += 1
        events.append(.activate)
        if suspendNextActivate {
            suspendNextActivate = false
            return await withCheckedContinuation { continuation in
                activateContinuation = continuation
            }
        }
        if activateResults.count > 1 {
            return activateResults.removeFirst()
        }
        return activateResults.first ?? true
    }
}

@MainActor
struct AudioSessionTests {
    @Test
    func pausesOnInterruptionAndResumesOnlyWhenSystemRequestsResume() {
        let backend = FakeAudioSessionBackend()
        let session = AudioSessionService(observeSystemNotifications: false, backend: backend)
        var playing = true
        var pauseCount = 0
        var resumeCount = 0

        session.isCurrentlyPlaying = { playing }
        session.onShouldPause = {
            playing = false
            pauseCount += 1
        }
        session.onShouldResume = {
            playing = true
            resumeCount += 1
        }

        // Call begins -> pauses playback.
        session.handleInterruption(type: .began, options: [])
        #expect(pauseCount == 1)
        #expect(playing == false)

        // Call ends with shouldResume -> resumes playback.
        session.handleInterruption(type: .ended, options: [.shouldResume])
        #expect(resumeCount == 1)
        #expect(playing == true)

        // Interruption begins, ends WITHOUT shouldResume -> stays paused.
        session.handleInterruption(type: .began, options: [])
        session.handleInterruption(type: .ended, options: [])
        #expect(pauseCount == 2)
        #expect(resumeCount == 1)
        #expect(playing == false)
    }

    @Test
    func pausesWhenHeadphonesOrBluetoothDisconnect() {
        let backend = FakeAudioSessionBackend()
        let session = AudioSessionService(observeSystemNotifications: false, backend: backend)
        var pauseCount = 0
        session.onShouldPause = { pauseCount += 1 }

        session.handleRouteChange(reason: .newDeviceAvailable)
        #expect(pauseCount == 0)

        session.handleRouteChange(reason: .oldDeviceUnavailable)
        #expect(pauseCount == 1)
    }

    @Test
    func switchesCategoryPolicyForAudioAndVideoAndRecoversFromReset() async {
        let session = AudioSessionService(observeSystemNotifications: false)
        session.configureForMedia(isVideo: false)
        await session.flushPendingOperations()
        #expect(AVAudioSession.sharedInstance().category == .playback)

        session.configureForMedia(isVideo: true)
        await session.flushPendingOperations()
        #expect(AVAudioSession.sharedInstance().category == .playback)
        #expect(AVAudioSession.sharedInstance().mode == .moviePlayback)

        session.handleMediaServicesReset()
        await session.flushPendingOperations()
        #expect(AVAudioSession.sharedInstance().category == .playback)
        #expect(AVAudioSession.sharedInstance().mode == .moviePlayback)
    }

    @Test
    func deduplicatesInFlightActivationAndRetriesAfterFailure() async {
        let backend = FakeAudioSessionBackend(activateResults: [true])
        await backend.holdNextActivate()
        let session = AudioSessionService(observeSystemNotifications: false, backend: backend)

        var firstResults: [Bool] = []
        session.activateForPlayback(isVideo: false) { firstResults.append($0) }
        session.activateForPlayback(isVideo: false) { firstResults.append($0) }

        await backend.waitForHeldActivate()
        await backend.releaseHeldActivate(result: false)
        await session.flushPendingOperations()

        #expect(firstResults == [false, false])
        #expect(await backend.activateCallCount == 1)

        // Retry after failure should invoke backend.activate() again and succeed.
        var retryResult: Bool?
        session.activateForPlayback(isVideo: false) { retryResult = $0 }
        await session.flushPendingOperations()

        #expect(retryResult == true)
        #expect(await backend.activateCallCount == 2)
    }

    @Test
    func interruptionCancelsQueuedActivationBeforeCallingOSBackend() async {
        let backend = FakeAudioSessionBackend()
        await backend.holdNextCategory()
        let session = AudioSessionService(observeSystemNotifications: false, backend: backend)

        // Start a category configuration and hold it in flight.
        session.configureForMedia(isVideo: false)
        await backend.waitForHeldCategory()

        // Queue activation behind the in-flight category call.
        var activationResult: Bool?
        session.activateForPlayback(isVideo: false) { activationResult = $0 }

        // Interruption begins before activation runs.
        session.handleInterruption(type: .began, options: [])
        #expect(activationResult == false)

        // Release the held category call and drain the queue.
        await backend.releaseHeldCategory(result: true)
        await session.flushPendingOperations()

        // Stale activation must NOT call backend.activate() after interruption began.
        #expect(await backend.activateCallCount == 0)
    }

    @Test
    func serializesCategorySwitchAndActivationInFIFOOrder() async {
        let backend = FakeAudioSessionBackend()
        let session = AudioSessionService(observeSystemNotifications: false, backend: backend)

        session.activateForPlayback(isVideo: false) { _ in }
        session.configureForMedia(isVideo: true)
        await session.flushPendingOperations()

        let events = await backend.events
        #expect(events == [
            .setCategory(isVideo: false),
            .activate,
            .setCategory(isVideo: true)
        ])
    }

    @Test
    func nowPlayingIncludesCachedArtworkAndReflectsPausedRate() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("player-np-test-\(UUID().uuidString)", isDirectory: true)
        let docs = tempRoot.appendingPathComponent("Documents", isDirectory: true)
        let artworkDir = tempRoot.appendingPathComponent("Artwork", isDirectory: true)
        let incomingDir = tempRoot.appendingPathComponent("Incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: artworkDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: incomingDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fileStore = try LocalFileStore(
            documentsURL: docs,
            artworkDirectoryURL: artworkDir,
            incomingDirectoryURL: incomingDir
        )
        let artworkLoader = ArtworkLoader(fileStore: fileStore)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64))
        let jpeg = renderer.jpegData(withCompressionQuality: 0.8) { ctx in
            UIColor.systemOrange.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        _ = try fileStore.saveArtwork(jpeg, filename: "cover.jpg")
        let loaded = await artworkLoader.loadImage(for: "cover.jpg")
        #expect(loaded != nil)

        let nowPlaying = NowPlayingService(artworkLoader: artworkLoader)
        let item = MediaItemRecord(
            id: UUID(),
            relativePath: "track.mp3",
            fingerprint: "fp-cover",
            title: "Cached Cover Track",
            format: "MP3",
            isVideo: false,
            duration: 300,
            position: 42,
            isPlayed: false,
            artworkFile: "cover.jpg",
            dateAdded: Date(),
            importState: .ready
        )

        nowPlaying.update(item: item, isPlaying: true, position: 42, duration: 300, rate: 1.5)
        let playingInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo
        #expect(playingInfo?[MPMediaItemPropertyTitle] as? String == "Cached Cover Track")
        #expect(playingInfo?[MPMediaItemPropertyArtwork] is MPMediaItemArtwork)
        #expect(playingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1.5)

        nowPlaying.update(item: item, isPlaying: false, position: 42, duration: 300, rate: 1.5)
        let pausedInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo
        #expect(pausedInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0.0)
        #expect(pausedInfo?[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double == 1.5)

        nowPlaying.update(item: nil, isPlaying: false, position: 0, duration: 0, rate: 1.0)
        #expect(MPNowPlayingInfoCenter.default().nowPlayingInfo == nil)
    }
}
