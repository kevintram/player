import AVFoundation
import Foundation
import Testing
import UIKit
@testable import Player

@MainActor
private final class ImmediateAudioSession: AudioSessionManaging {
    var onShouldPause: (@MainActor () -> Void)?
    var onShouldResume: (@MainActor () -> Void)?
    var isCurrentlyPlaying: (@MainActor () -> Bool)?
    func configureForMedia(isVideo: Bool) {}
    func activateForPlayback(isVideo: Bool, completion: (@MainActor (Bool) -> Void)?) { completion?(true) }
    func handleInterruption(type: AVAudioSession.InterruptionType, options: AVAudioSession.InterruptionOptions) {}
    func handleRouteChange(reason: AVAudioSession.RouteChangeReason) {}
    func handleMediaServicesReset() {}
}

@MainActor
struct LibraryStoreAndFormattingTests {
    @Test
    func filtersByAllAudioVideoAndSearchesCaseAndAccentInsensitively() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let dataActor = LibraryDataActor(modelContainer: container)
        let loader = ArtworkLoader(fileStore: fileStore)
        let store = LibraryStore(dataActor: dataActor, fileStore: fileStore, artworkLoader: loader)

        try await dataActor.insertReadyItem(
            id: UUID(),
            relativePath: "cafe.mp3",
            fingerprint: "fp-1",
            title: "Café Conversations",
            format: "MP3",
            isVideo: false,
            duration: 4920,
            artworkFile: nil,
            dateAdded: Date(timeIntervalSince1970: 100)
        )
        try await dataActor.insertReadyItem(
            id: UUID(),
            relativePath: "talk.mp4",
            fingerprint: "fp-2",
            title: "Designing Calm Tech",
            format: "MP4",
            isVideo: true,
            duration: 2880,
            artworkFile: nil,
            dateAdded: Date(timeIntervalSince1970: 200)
        )

        await store.reload()
        #expect(store.filteredItems.count == 2)

        store.filter = .audio
        #expect(store.filteredItems.map(\.title) == ["Café Conversations"])

        store.filter = .video
        #expect(store.filteredItems.map(\.title) == ["Designing Calm Tech"])

        store.filter = .all
        #expect(store.items(matching: "cafe").map(\.title) == ["Café Conversations"])
        #expect(store.items(matching: "CALM").map(\.title) == ["Designing Calm Tech"])
        #expect(store.items(matching: "nonexistent").isEmpty)
    }

    @Test
    func deleteRemovesDBItemFileAndArtwork() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let dataActor = LibraryDataActor(modelContainer: container)
        let loader = ArtworkLoader(fileStore: fileStore)
        let store = LibraryStore(dataActor: dataActor, fileStore: fileStore, artworkLoader: loader)

        fileStore.seedDocumentFile(relativePath: "ep.mp3", fingerprint: "fp-ep")
        _ = try fileStore.saveArtwork(Data([1, 2, 3]), filename: "ep.jpg")

        let itemID = UUID()
        try await dataActor.insertReadyItem(
            id: itemID,
            relativePath: "ep.mp3",
            fingerprint: "fp-ep",
            title: "Episode",
            format: "MP3",
            isVideo: false,
            duration: 600,
            artworkFile: "ep.jpg",
            dateAdded: Date()
        )

        await store.reload()
        var deletedCallbackID: UUID?
        store.onItemDeleted = { deletedCallbackID = $0 }

        await store.deleteItem(id: itemID)

        #expect(deletedCallbackID == itemID)
        #expect(store.items.isEmpty)
        #expect(!fileStore.fileExists(atRelativePath: "ep.mp3"))
        #expect(fileStore.savedArtworkData(for: "ep.jpg") == nil)
    }

    @Test
    func formatsDurationsAndImportErrorAlerts() {
        #expect(DurationFormatter.formatLength(4920) == "1h 22m")
        #expect(DurationFormatter.formatRemaining(10_080) == "2h 48m left")
        #expect(DurationFormatter.formatClock(4460) == "1:14:20")
        #expect(DurationFormatter.formatNegativeRemaining(1248) == "\u{2212}20:48")
        #expect(DurationFormatter.formatSpeed(1.0) == "1×")
        #expect(DurationFormatter.formatSpeed(1.5) == "1.5×")

        let single = ImportErrorAlert.content(for: [
            ImportFailure(filename: "Designing calm tech.mkv", reason: .unsupportedFormat("MKV"))
        ])
        #expect(single?.title == "Can’t Import “Designing calm tech.mkv”")
        #expect(single?.message == "MKV files aren’t supported.")

        let multiple = ImportErrorAlert.content(for: [
            ImportFailure(filename: "a.mkv", reason: .unsupportedFormat("MKV")),
            ImportFailure(filename: "b.mp4", reason: .iCloudDownloadFailed)
        ])
        #expect(multiple?.title == "Couldn’t Import 2 Files")
        #expect(multiple?.message == "a.mkv\nb.mp4")
    }

    @Test
    func tracksRecentlyPlayedOrderAndCapsAtThree() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let dataActor = LibraryDataActor(modelContainer: container)
        let loader = ArtworkLoader(fileStore: fileStore)
        let store = LibraryStore(dataActor: dataActor, fileStore: fileStore, artworkLoader: loader)
        let clock = FakeClock(now: Date(timeIntervalSince1970: 5_000))
        let suiteName = "com.kevintram.player.recent.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = SettingsStore(userDefaults: defaults)
        let queueStore = QueueStore(dataActor: dataActor)

        var ids: [UUID] = []
        for idx in 1...4 {
            let id = UUID()
            ids.append(id)
            try await dataActor.insertReadyItem(
                id: id,
                relativePath: "track-\(idx).mp3",
                fingerprint: "fp-recent-\(idx)",
                title: "Track \(idx)",
                format: "MP3",
                isVideo: false,
                duration: 180,
                artworkFile: nil,
                dateAdded: Date(timeIntervalSince1970: Double(idx * 100))
            )
        }

        await store.reload()
        #expect(store.recentlyPlayed().isEmpty)

        // Restoring an item without starting playback must not stamp lastPlayedAt.
        let playback = PlaybackController(
            dataActor: dataActor,
            fileStore: fileStore,
            settings: settings,
            clock: clock,
            queueStore: queueStore
        )
        settings.nowPlayingItemID = ids[0]
        playback.restoreLastPlayedItem(from: store.items)
        await playback.flushPendingPersistence()
        await store.reload()
        #expect(store.recentlyPlayed().isEmpty)

        // Playing 4 items in sequence records lastPlayedAt and caps Recently Played at 3 newest.
        for id in ids {
            let item = try #require(store.item(withID: id))
            clock.advance(by: 10)
            playback.loadAndPlay(item)
            await playback.flushPendingPersistence()
        }
        await store.reload()
        #expect(store.recentlyPlayed(limit: 3).map(\.title) == ["Track 4", "Track 3", "Track 2"])

        // Replaying Track 1 promotes it to the front.
        let first = try #require(store.item(withID: ids[0]))
        clock.advance(by: 10)
        playback.loadAndPlay(first)
        await playback.flushPendingPersistence()
        await store.reload()
        #expect(store.recentlyPlayed(limit: 3).map(\.title) == ["Track 1", "Track 4", "Track 3"])
    }

    @Test
    func dataActorRunsOffMainThreadAndHandlesBatchedPlaceholdersFingerprintsAndChunkedDeletes() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let dataActor = LibraryDataActor(modelContainer: container)

        // Verify executor runs off main thread when called from @MainActor.
        let ranOnMain = await dataActor.isExecutingOnMainThreadForTesting()
        #expect(!ranOnMain)

        // Batch insert >200 placeholders to exercise chunked delete boundary (chunkSize == 200).
        let count = 250
        let now = Date(timeIntervalSince1970: 1_000)
        var seeds: [PlaceholderSeed] = []
        for idx in 0..<count {
            seeds.append(
                PlaceholderSeed(
                    id: UUID(),
                    relativePath: "file-\(idx).mp3",
                    fingerprint: "fp-batch-\(idx)",
                    title: "Batch \(idx)",
                    format: "MP3",
                    isVideo: false,
                    dateAdded: now.addingTimeInterval(Double(idx)),
                    importState: idx == 0 ? .ready : .waiting
                )
            )
        }
        try await dataActor.insertPlaceholders(seeds)

        let all = try await dataActor.fetchAllLibraryRecords()
        #expect(all.count == count)

        // Only .ready items match containsReadyFingerprint; .waiting and empty strings do not.
        #expect(try await dataActor.containsReadyFingerprint("fp-batch-0") == true)
        #expect(try await dataActor.containsReadyFingerprint("fp-batch-1") == false)
        #expect(try await dataActor.containsReadyFingerprint("") == false)
        #expect(try await dataActor.containsReadyFingerprint("nonexistent") == false)

        // Chunked delete removes all 250 rows in a single transaction.
        try await dataActor.deleteItems(ids: seeds.map(\.id))
        #expect(try await dataActor.fetchAllLibraryRecords().isEmpty)
    }

    @Test
    func scrubberPreservesExactZeroAndOneBoundaries() {
        let scrubber = ScrubberControl()
        scrubber.frame = CGRect(x: 0, y: 0, width: 300, height: 36)
        scrubber.layoutIfNeeded()

        scrubber.setProgress(0.00005)
        #expect(scrubber.progress == 0.00005)
        scrubber.setProgress(0.0)
        #expect(scrubber.progress == 0.0)

        scrubber.setProgress(0.99995)
        #expect(scrubber.progress == 0.99995)
        scrubber.setProgress(1.0)
        #expect(scrubber.progress == 1.0)

        scrubber.setProgress(.nan)
        #expect(scrubber.progress == 0.0)
    }

    @Test
    func ambientBackdropComputesLuminanceAndCachesWithEviction() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 600), format: format)
        let bright = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 600))
        }
        let dark = renderer.image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 600))
        }

        let brightBackdrop = try #require(PlayerViewController.makeBackdrop(from: bright))
        let darkBackdrop = try #require(PlayerViewController.makeBackdrop(from: dark))
        #expect(brightBackdrop.luminance > 0.9)
        #expect(darkBackdrop.luminance < 0.1)
        #expect(brightBackdrop.image.size == CGSize(width: 96, height: 96))

        // Extreme aspect ratio still yields valid >= 1px output and accurate luminance.
        let wideRenderer = UIGraphicsImageRenderer(size: CGSize(width: 2000, height: 10), format: format)
        let wideWhite = wideRenderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 2000, height: 10))
        }
        let wideBackdrop = try #require(PlayerViewController.makeBackdrop(from: wideWhite))
        #expect(wideBackdrop.luminance > 0.9)
        #expect(wideBackdrop.image.size.height >= 1)

        let loader = ArtworkLoader(fileStore: FakeFileStore())
        loader.storeBackdrop(brightBackdrop, for: "bright.jpg")
        let cached = try #require(loader.cachedBackdrop(for: "bright.jpg"))
        #expect(cached.luminance == brightBackdrop.luminance)
        loader.evict(filename: "bright.jpg")
        #expect(loader.cachedBackdrop(for: "bright.jpg") == nil)
    }

    @Test
    func playerArtworkShadowPathMatchesBoundsAfterLayoutAndVideoToAudioSwitch() throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let suiteName = "com.kevintram.player.shadow.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let env = AppEnvironment(
            modelContainer: container,
            fileStore: FakeFileStore(),
            mediaInspector: FakeMediaInspector(),
            clock: FakeClock(),
            settings: SettingsStore(userDefaults: defaults),
            audioSession: ImmediateAudioSession()
        )

        let videoTrack = MediaItemRecord(
            id: UUID(),
            relativePath: "v.mp4",
            fingerprint: "fp-v",
            title: "Video",
            format: "MP4",
            isVideo: true,
            duration: 120,
            position: 0,
            isPlayed: false,
            artworkFile: nil,
            dateAdded: Date(),
            importState: .ready
        )
        let audioTrack = MediaItemRecord(
            id: UUID(),
            relativePath: "a.m4a",
            fingerprint: "fp-a",
            title: "Audio",
            format: "M4A",
            isVideo: false,
            duration: 120,
            position: 0,
            isPlayed: false,
            artworkFile: nil,
            dateAdded: Date(),
            importState: .ready
        )

        env.playbackController.load(videoTrack, autoplay: false, savePrevious: false)
        let vc = PlayerViewController(environment: env)
        vc.loadViewIfNeeded()
        vc.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        vc.updateProperties()
        vc.view.layoutIfNeeded()

        env.playbackController.load(audioTrack, autoplay: false, savePrevious: false)
        vc.updateProperties()
        vc.view.layoutIfNeeded()

        let shadowPath = try #require(vc.artworkShadowContainer.layer.shadowPath)
        #expect(shadowPath.boundingBox == vc.artworkShadowContainer.bounds)
        #expect(abs(vc.artworkShadowContainer.bounds.width - vc.artworkShadowContainer.bounds.height) < 1)
    }

    @Test
    func storeIndexesAndCachesStayConsistentAcrossPatchesDeletesAndQueueOps() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let dataActor = LibraryDataActor(modelContainer: container)
        let store = LibraryStore(dataActor: dataActor, fileStore: fileStore, artworkLoader: ArtworkLoader(fileStore: fileStore))
        let queueStore = QueueStore(dataActor: dataActor)

        let id1 = UUID()
        let id2 = UUID()
        let id3 = UUID()
        let now = Date(timeIntervalSince1970: 5_000)

        for (idx, (id, title, isVideo)) in [(id1, "Café Alpha", false), (id2, "Video Beta", true), (id3, "Audio Gamma", false)].enumerated() {
            fileStore.seedDocumentFile(relativePath: "f\(idx).mp3", fingerprint: "fp-c-\(idx)")
            try await dataActor.insertReadyItem(
                id: id,
                relativePath: "f\(idx).mp3",
                fingerprint: "fp-c-\(idx)",
                title: title,
                format: isVideo ? "MP4" : "MP3",
                isVideo: isVideo,
                duration: 300,
                artworkFile: nil,
                dateAdded: now.addingTimeInterval(Double(idx * 10))
            )
        }

        await store.reload()
        // Warm all derived caches first.
        store.filter = .audio
        #expect(store.filteredItems.count == 2)
        store.filter = .video
        #expect(store.filteredItems.count == 1)
        #expect(store.items(matching: "cafe").map(\.id) == [id1])
        #expect(store.recentlyPlayed(limit: 1).isEmpty)

        // Playback patch invalidates derived caches while keeping O(1) lookup exact.
        store.applyPlaybackPatch(id: id1, position: 95, isPlayed: false, lastPlayedAt: now.addingTimeInterval(100))
        store.applyPlaybackPatch(id: id3, position: 20, isPlayed: false, lastPlayedAt: now.addingTimeInterval(200))
        #expect(store.recentlyPlayed(limit: 1).map(\.id) == [id3])
        #expect(store.recentlyPlayed(limit: 3).map(\.id) == [id3, id1])
        #expect(store.items(matching: "cafe").first?.position == 95)
        store.filter = .audio
        #expect(store.filteredItems.first(where: { $0.id == id1 })?.position == 95)

        // Delete earliest item in sorted array (id3, newest dateAdded) and verify shifted indices stay accurate.
        await store.deleteItem(id: id3)
        #expect(store.item(withID: id3) == nil)
        #expect(store.item(withID: id2)?.title == "Video Beta")
        #expect(store.item(withID: id1)?.title == "Café Alpha")

        // QueueStore O(1) entry(withID:) stays accurate across playNext, move, patch, remove, and clear.
        await queueStore.playLast(itemID: id1)
        await queueStore.playNext(itemID: id2)
        let entry2ID = try #require(queueStore.entries.first?.entryID)
        let entry1ID = try #require(queueStore.entries.last?.entryID)
        #expect(queueStore.entry(withID: entry2ID)?.item.id == id2)
        #expect(queueStore.entry(withID: entry1ID)?.item.id == id1)

        await queueStore.move(from: 1, to: 0)
        #expect(queueStore.entry(withID: entry1ID)?.sortIndex == 0)
        queueStore.applyPlaybackPatch(id: id1, position: 120)
        #expect(queueStore.entry(withID: entry1ID)?.item.position == 120)

        await queueStore.remove(entryID: entry2ID)
        #expect(queueStore.entry(withID: entry2ID) == nil)
        #expect(queueStore.entry(withID: entry1ID)?.item.id == id1)

        await queueStore.clear()
        #expect(queueStore.entry(withID: entry1ID) == nil)
    }

    @Test
    func artworkLoaderDownsamplesByBucketAndEvictsAllBuckets() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("player-art-bucket-\(UUID().uuidString)", isDirectory: true)
        let docs = tempRoot.appendingPathComponent("Documents", isDirectory: true)
        let art = tempRoot.appendingPathComponent("Artwork", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: art, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fileStore = try LocalFileStore(documentsURL: docs, artworkDirectoryURL: art, incomingDirectoryURL: nil)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let largeRenderer = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 1200), format: format)
        let largeJPEG = largeRenderer.jpegData(withCompressionQuality: 0.85) { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 1200))
        }
        _ = try fileStore.saveArtwork(largeJPEG, filename: "cover.jpg")

        let smallRenderer = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 80), format: format)
        let smallJPEG = smallRenderer.jpegData(withCompressionQuality: 0.85) { ctx in
            UIColor.systemOrange.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 80, height: 80))
        }
        _ = try fileStore.saveArtwork(smallJPEG, filename: "small.jpg")

        let loader = ArtworkLoader(fileStore: fileStore)
        let thumb = try #require(await loader.loadImage(for: "cover.jpg", bucket: .thumbnail))
        let large = try #require(await loader.loadImage(for: "cover.jpg", bucket: .large))
        let small = try #require(await loader.loadImage(for: "small.jpg", bucket: .thumbnail))

        #expect(max(thumb.size.width, thumb.size.height) <= 240)
        #expect(max(large.size.width, large.size.height) == 600)
        #expect(max(small.size.width, small.size.height) == 80)
        #expect(loader.cachedImage(for: "cover.jpg", bucket: .thumbnail) != nil)
        #expect(loader.cachedImage(for: "cover.jpg", bucket: .large) != nil)

        loader.evict(filename: "cover.jpg")
        #expect(loader.cachedImage(for: "cover.jpg", bucket: .thumbnail) == nil)
        #expect(loader.cachedImage(for: "cover.jpg", bucket: .large) == nil)

        // Prefetch populates cache asynchronously.
        loader.prefetch(filenames: ["cover.jpg"], bucket: .thumbnail)
        for _ in 0..<50 where loader.cachedImage(for: "cover.jpg", bucket: .thumbnail) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(loader.cachedImage(for: "cover.jpg", bucket: .thumbnail) != nil)

        // Prefetch + immediate cancel followed by settle must never poison missingFilenames.
        loader.evict(filename: "cover.jpg")
        loader.prefetch(filenames: ["cover.jpg"], bucket: .thumbnail)
        loader.cancelPrefetch(filenames: ["cover.jpg"], bucket: .thumbnail)
        try await Task.sleep(for: .milliseconds(30))
        #expect(!loader.isKnownMissing(filename: "cover.jpg"))

        // Prefetch promoted by loadImage survives cancelPrefetch and returns the decoded image.
        loader.prefetch(filenames: ["cover.jpg"], bucket: .thumbnail)
        async let promoted = loader.loadImage(for: "cover.jpg", bucket: .thumbnail)
        loader.cancelPrefetch(filenames: ["cover.jpg"], bucket: .thumbnail)
        #expect(await promoted != nil)
    }

    @Test
    func speedPopoverReadoutTapCyclesThroughPresetsAndWrapsAround() throws {
        // Pure cycling math: exact presets, between presets, out-of-range, and non-finite.
        #expect(SpeedPopoverViewController.nextPresetSpeed(after: 0.5) == 0.8)
        #expect(SpeedPopoverViewController.nextPresetSpeed(after: 0.8) == 1.0)
        #expect(SpeedPopoverViewController.nextPresetSpeed(after: 1.0) == 1.3)
        #expect(SpeedPopoverViewController.nextPresetSpeed(after: 1.1) == 1.3)
        #expect(SpeedPopoverViewController.nextPresetSpeed(after: 1.3) == 1.5)
        #expect(SpeedPopoverViewController.nextPresetSpeed(after: 1.4) == 1.5)
        #expect(SpeedPopoverViewController.nextPresetSpeed(after: 1.5) == 1.8)
        #expect(SpeedPopoverViewController.nextPresetSpeed(after: 1.8) == 2.0)
        #expect(SpeedPopoverViewController.nextPresetSpeed(after: 2.0) == 0.8)
        #expect(SpeedPopoverViewController.nextPresetSpeed(after: 2.5) == 0.8)
        #expect(SpeedPopoverViewController.nextPresetSpeed(after: .nan) == 0.8)

        // End-to-end UI control: tapping readoutButton advances PlaybackController.rate and updates label.
        let container = try Persistence.makeModelContainer(inMemory: true)
        let suiteName = "com.kevintram.player.speedcycle.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let env = AppEnvironment(
            modelContainer: container,
            fileStore: FakeFileStore(),
            mediaInspector: FakeMediaInspector(),
            clock: FakeClock(),
            settings: SettingsStore(userDefaults: defaults),
            audioSession: ImmediateAudioSession()
        )
        env.playbackController.setSpeed(1.0)

        let vc = SpeedPopoverViewController(playbackController: env.playbackController)
        vc.loadViewIfNeeded()
        vc.updateProperties()
        #expect(vc.readoutButton.attributedTitle(for: .normal)?.string == "1×")

        let expectedCycle: [(Double, String)] = [
            (1.3, "1.3×"),
            (1.5, "1.5×"),
            (1.8, "1.8×"),
            (2.0, "2×"),
            (0.8, "0.8×"),
            (1.0, "1×")
        ]
        for (expectedRate, expectedText) in expectedCycle {
            vc.readoutButton.sendActions(for: .touchUpInside)
            vc.updateProperties()
            #expect(abs(env.playbackController.rate - expectedRate) < 0.001)
            #expect(vc.readoutButton.attributedTitle(for: .normal)?.string == expectedText)
            #expect(vc.readoutButton.accessibilityLabel == "Playback speed, \(expectedText)")
        }

        // Step buttons (+/-) step forward/backward through presets and disable at ends (0.8 and 2.0).
        #expect(SpeedPopoverViewController.previousStepSpeed(before: 0.5) == nil)
        #expect(SpeedPopoverViewController.previousStepSpeed(before: 0.8) == nil)
        #expect(SpeedPopoverViewController.previousStepSpeed(before: 1.2) == 1.0)
        #expect(SpeedPopoverViewController.previousStepSpeed(before: 2.5) == 2.0)
        #expect(SpeedPopoverViewController.nextStepSpeed(after: 0.5) == 0.8)
        #expect(SpeedPopoverViewController.nextStepSpeed(after: 1.2) == 1.3)
        #expect(SpeedPopoverViewController.nextStepSpeed(after: 2.0) == nil)
        #expect(SpeedPopoverViewController.nextStepSpeed(after: 2.5) == nil)

        env.playbackController.setSpeed(0.8)
        vc.updateProperties()
        #expect(!vc.decrementButton.isEnabled)
        #expect(vc.incrementButton.isEnabled)

        for expectedRate in [1.0, 1.3, 1.5, 1.8, 2.0] {
            vc.incrementButton.sendActions(for: .touchUpInside)
            vc.updateProperties()
            #expect(abs(env.playbackController.rate - expectedRate) < 0.001)
        }
        #expect(vc.decrementButton.isEnabled)
        #expect(!vc.incrementButton.isEnabled)

        for expectedRate in [1.8, 1.5, 1.3, 1.0, 0.8] {
            vc.decrementButton.sendActions(for: .touchUpInside)
            vc.updateProperties()
            #expect(abs(env.playbackController.rate - expectedRate) < 0.001)
        }
        #expect(!vc.decrementButton.isEnabled)
        #expect(vc.incrementButton.isEnabled)
    }

    @Test
    func playerTransportButtonsPreserveAccessibilityAnimatePlayPauseSkipAndResetCleanly() throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let suiteName = "com.kevintram.player.transport.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let env = AppEnvironment(
            modelContainer: container,
            fileStore: FakeFileStore(),
            mediaInspector: FakeMediaInspector(),
            clock: FakeClock(),
            settings: SettingsStore(userDefaults: defaults),
            audioSession: ImmediateAudioSession()
        )

        let track = MediaItemRecord(
            id: UUID(),
            relativePath: "ep.m4a",
            fingerprint: "fp-ep",
            title: "Episode",
            format: "M4A",
            isVideo: false,
            duration: 600,
            position: 100,
            isPlayed: false,
            artworkFile: nil,
            dateAdded: Date(),
            importState: .ready
        )
        env.playbackController.load(track, autoplay: false, savePrevious: false)

        // Attach to a real UIWindow and drive appearance lifecycle so on-window symbol animations run.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        let vc = PlayerViewController(environment: env)
        window.rootViewController = vc
        window.makeKeyAndVisible()
        vc.beginAppearanceTransition(true, animated: false)
        vc.endAppearanceTransition()
        vc.view.layoutIfNeeded()
        defer {
            vc.beginAppearanceTransition(false, animated: false)
            vc.endAppearanceTransition()
            window.isHidden = true
            window.rootViewController = nil
        }

        #expect(vc.skipBackButton.isAccessibilityElement)
        #expect(vc.skipBackButton.accessibilityTraits.contains(.button))
        #expect(vc.skipBackButton.accessibilityLabel == "Skip Back 15 Seconds")
        #expect(vc.skipForwardButton.isAccessibilityElement)
        #expect(vc.skipForwardButton.accessibilityTraits.contains(.button))
        #expect(vc.skipForwardButton.accessibilityLabel == "Skip Forward 30 Seconds")
        #expect(vc.playPauseButton.isAccessibilityElement)
        #expect(vc.playPauseButton.accessibilityTraits.contains(.button))
        #expect(vc.playPauseButton.accessibilityLabel == "Play")

        // Play/Pause toggles update both accessibilityLabel and rendered glyph opacity/images while visible on-window.
        #expect(vc.playPauseButton.playPauseImagesLoadedForTesting)
        #expect(!vc.playPauseButton.isShowingPauseForTesting)
        env.playbackController.play()
        vc.updateProperties()
        #expect(vc.playPauseButton.accessibilityLabel == "Pause")
        #expect(vc.playPauseButton.isShowingPauseForTesting)

        env.playbackController.pause()
        vc.updateProperties()
        #expect(vc.playPauseButton.accessibilityLabel == "Play")
        #expect(!vc.playPauseButton.isShowingPauseForTesting)

        // Tint color propagates synchronously to SkipIntervalGlyphView's CGColor stroke.
        #expect(vc.skipForwardButton.skipRingStrokeColorForTesting != nil)

        // Rapid skip taps stack additive spin animations, attach strokeWhip, and advance playback position.
        vc.skipForwardButton.isHighlighted = true
        #expect(vc.skipForwardButton.highlightAlphaForTesting == 1)
        vc.skipForwardButton.isHighlighted = false
        #expect(vc.skipForwardButton.highlightAlphaForTesting == 0)
        vc.skipForwardButton.sendActions(for: .touchUpInside)
        vc.skipForwardButton.sendActions(for: .touchUpInside)
        #expect(vc.skipForwardButton.activeSkipSpinAnimationCountForTesting == 2)
        #expect(vc.skipForwardButton.hasActiveStrokeWhipForTesting)
        #expect(abs(env.playbackController.position - 160) < 0.01)

        vc.skipBackButton.sendActions(for: .touchUpInside)
        #expect(vc.skipBackButton.activeSkipSpinAnimationCountForTesting == 1)
        #expect(vc.skipBackButton.hasActiveStrokeWhipForTesting)
        #expect(abs(env.playbackController.position - 145) < 0.01)

        // Disabling while highlighted clears isHighlighted, highlight pill, and transform.
        vc.skipBackButton.isHighlighted = true
        vc.skipBackButton.isEnabled = false
        #expect(!vc.skipBackButton.isHighlighted)
        #expect(vc.skipBackButton.highlightAlphaForTesting == 0)
        #expect(vc.skipBackButton.iconTransformForTesting == .identity)
        #expect(vc.skipBackButton.accessibilityTraits.contains(.notEnabled))
        vc.skipBackButton.isEnabled = true
        #expect(!vc.skipBackButton.accessibilityTraits.contains(.notEnabled))

        // Backgrounding while highlighted resets transient state, spin animations, and strokeWhip cleanly.
        vc.skipForwardButton.isHighlighted = true
        vc.handleDidEnterBackground()
        #expect(!vc.skipForwardButton.isHighlighted)
        #expect(vc.skipForwardButton.highlightAlphaForTesting == 0)
        #expect(vc.skipForwardButton.iconTransformForTesting == .identity)
        #expect(vc.skipForwardButton.activeSkipSpinAnimationCountForTesting == 0)
        #expect(!vc.skipForwardButton.hasActiveStrokeWhipForTesting)
        vc.handleWillEnterForeground()
    }
}
