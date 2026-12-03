import AVFoundation
import MediaPlayer
import Testing
import UIKit
@testable import Player

@MainActor
struct AudioSessionTests {
    @Test
    func pausesOnInterruptionAndResumesOnlyWhenSystemRequestsResume() {
        let session = AudioSessionService(observeSystemNotifications: false)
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
        let session = AudioSessionService(observeSystemNotifications: false)
        var pauseCount = 0
        session.onShouldPause = { pauseCount += 1 }

        session.handleRouteChange(reason: .newDeviceAvailable)
        #expect(pauseCount == 0)

        session.handleRouteChange(reason: .oldDeviceUnavailable)
        #expect(pauseCount == 1)
    }

    @Test
    func switchesCategoryPolicyForAudioAndVideoAndRecoversFromReset() {
        let session = AudioSessionService(observeSystemNotifications: false)
        session.configureForMedia(isVideo: false)
        #expect(AVAudioSession.sharedInstance().category == .playback)

        session.configureForMedia(isVideo: true)
        #expect(AVAudioSession.sharedInstance().category == .playback)
        #expect(AVAudioSession.sharedInstance().mode == .moviePlayback)

        session.handleMediaServicesReset()
        #expect(AVAudioSession.sharedInstance().category == .playback)
        #expect(AVAudioSession.sharedInstance().mode == .moviePlayback)
    }

    @Test
    func nowPlayingIncludesCachedArtworkOnInitialUpdate() async throws {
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
        let info = MPNowPlayingInfoCenter.default().nowPlayingInfo
        #expect(info?[MPMediaItemPropertyTitle] as? String == "Cached Cover Track")
        #expect(info?[MPMediaItemPropertyArtwork] is MPMediaItemArtwork)
        #expect(info?[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1.5)

        nowPlaying.update(item: nil, isPlaying: false, position: 0, duration: 0, rate: 1.0)
        #expect(MPNowPlayingInfoCenter.default().nowPlayingInfo == nil)
    }
}
