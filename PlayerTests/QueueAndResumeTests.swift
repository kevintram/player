import Foundation
import Synchronization
import Testing
@testable import Player

@MainActor
struct QueueAndResumeTests {
    @Test
    func resumePolicyMarksPlayedWithinLast30SecondsOr98Percent() {
        // 10-minute file (600s): 31s left (94.8%) is not played; 30s left IS played.
        #expect(!ResumePolicy.isNearEnd(position: 569, duration: 600))
        #expect(ResumePolicy.isNearEnd(position: 570, duration: 600))

        // 1-hour file (3600s): 97.8% (3520s) is not played; >= 98% (3528s) IS played.
        #expect(!ResumePolicy.isNearEnd(position: 3520, duration: 3600))
        #expect(ResumePolicy.isNearEnd(position: 3528, duration: 3600))

        let nearEnd = ResumePolicy.persistedState(position: 3575, duration: 3600)
        #expect(nearEnd.position == 0)
        #expect(nearEnd.isPlayed == true)

        let mid = ResumePolicy.persistedState(position: 1200, duration: 3600)
        #expect(mid.position == 1200)
        #expect(mid.isPlayed == false)

        // Short 20s clip: 10s (50%) must NOT be marked played, 19.7s (98.5%) IS marked played.
        #expect(!ResumePolicy.isNearEnd(position: 10, duration: 20))
        #expect(ResumePolicy.isNearEnd(position: 19.7, duration: 20))
    }

    @Test
    func savesPeriodicallyWithFakeClockAndRestoresPosition() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let dataActor = LibraryDataActor(modelContainer: container)
        let fileStore = FakeFileStore()
        let clock = FakeClock(now: Date(timeIntervalSince1970: 1_000))
        let suiteName = "com.kevintram.player.resume.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = SettingsStore(userDefaults: defaults)
        let queueStore = QueueStore(dataActor: dataActor)

        let itemID = UUID()
        try await dataActor.insertReadyItem(
            id: itemID,
            relativePath: "book.m4b",
            fingerprint: "fp-book",
            title: "Part 2 — Trunk",
            format: "M4B",
            isVideo: false,
            duration: 3600,
            artworkFile: nil,
            dateAdded: clock.now()
        )
        let records = try await dataActor.fetchAllLibraryRecords()
        let record = try #require(records.first)

        let playback = PlaybackController(
            dataActor: dataActor,
            fileStore: fileStore,
            settings: settings,
            clock: clock,
            queueStore: queueStore
        )
        playback.load(record, autoplay: false)
        playback.previewScrub(to: 420)

        // Within 5 seconds, non-forced save should be throttled.
        clock.advance(by: 3)
        playback.persistCurrentPosition(force: false)
        var fetched = try #require(try await dataActor.fetchAllLibraryRecords().first)
        #expect(fetched.position == 0)

        // After >= 5 seconds, periodic save persists position.
        clock.advance(by: 2)
        playback.persistCurrentPosition(force: false)
        try await Task.sleep(for: .milliseconds(50))
        fetched = try #require(try await dataActor.fetchAllLibraryRecords().first)
        #expect(fetched.position == 420)
        #expect(fetched.isPlayed == false)

        // Restoring into a fresh PlaybackController picks up saved position.
        let restored = PlaybackController(
            dataActor: dataActor,
            fileStore: fileStore,
            settings: settings,
            clock: clock,
            queueStore: queueStore
        )
        restored.restoreLastPlayedItem(from: [fetched])
        #expect(restored.currentItem?.id == itemID)
        #expect(restored.position == 420)
    }

    @Test
    func queueSupportsPlayNextPlayLastReorderRemoveClearAndAutoplay() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let dataActor = LibraryDataActor(modelContainer: container)
        let fileStore = FakeFileStore()
        let clock = FakeClock()
        let suiteName = "com.kevintram.player.queue.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = SettingsStore(userDefaults: defaults)
        let queueStore = QueueStore(dataActor: dataActor)

        let id1 = UUID()
        let id2 = UUID()
        let id3 = UUID()
        for (idx, id) in [id1, id2, id3].enumerated() {
            try await dataActor.insertReadyItem(
                id: id,
                relativePath: "track-\(idx + 1).mp3",
                fingerprint: "fp-\(idx + 1)",
                title: "Track \(idx + 1)",
                format: "MP3",
                isVideo: false,
                duration: 300,
                artworkFile: nil,
                dateAdded: clock.now()
            )
        }

        // Play Last / Play Next ordering.
        await queueStore.playLast(itemID: id2)
        await queueStore.playLast(itemID: id3)
        await queueStore.playNext(itemID: id1)
        #expect(queueStore.entries.map(\.item.id) == [id1, id2, id3])

        // Reorder: move index 2 (id3) to index 0.
        await queueStore.move(from: 2, to: 0)
        #expect(queueStore.entries.map(\.item.id) == [id3, id1, id2])

        // Remove middle item (id1).
        let middleEntryID = queueStore.entries[1].entryID
        await queueStore.remove(entryID: middleEntryID)
        #expect(queueStore.entries.map(\.item.id) == [id3, id2])

        // Autoplay next when current item ends.
        let playback = PlaybackController(
            dataActor: dataActor,
            fileStore: fileStore,
            settings: settings,
            clock: clock,
            queueStore: queueStore
        )
        let items = try await dataActor.fetchAllLibraryRecords()
        let current = try #require(items.first { $0.id == id1 })
        playback.load(current, autoplay: false)

        await playback.handleItemDidPlayToEnd()
        // Allow any async background persist tasks to settle to ensure finished track stays marked played.
        try await Task.sleep(for: .milliseconds(80))
        #expect(playback.currentItem?.id == id3)
        #expect(queueStore.entries.map(\.item.id) == [id2])

        // Finished item must stay marked played with position 0 even after loading next track.
        let updatedFinished = try #require(try await dataActor.fetchAllLibraryRecords().first { $0.id == id1 })
        #expect(updatedFinished.isPlayed == true)
        #expect(updatedFinished.position == 0)

        // Marking current item played updates both PlaybackController and SwiftData.
        await playback.setCurrentItemPlayed(true)
        #expect(playback.currentItem?.isPlayed == true)
        #expect(playback.position == 0)
        let persistedCurrent = try #require(try await dataActor.fetchAllLibraryRecords().first { $0.id == id3 })
        #expect(persistedCurrent.isPlayed == true)

        // Clear queue.
        await queueStore.clear()
        #expect(queueStore.entries.isEmpty)
    }

    @Test
    func playbackPatchesKeepLibraryAndQueueInSyncWithoutReloadNotifications() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let inspector = FakeMediaInspector()
        let clock = FakeClock(now: Date(timeIntervalSince1970: 5_000))
        let suiteName = "com.kevintram.player.patch.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let env = AppEnvironment(
            modelContainer: container,
            fileStore: fileStore,
            mediaInspector: inspector,
            clock: clock,
            settings: SettingsStore(userDefaults: defaults),
            audioSession: nil,
            nowPlaying: nil
        )

        let id = UUID()
        try await env.dataActor.insertReadyItem(
            id: id,
            relativePath: "ep.m4a",
            fingerprint: "fp-patch",
            title: "Patch Test",
            format: "M4A",
            isVideo: false,
            duration: 1_000,
            artworkFile: nil,
            dateAdded: clock.now()
        )
        await env.libraryStore.reload()
        await env.queueStore.playLast(itemID: id)

        let notificationCount = Mutex(0)
        let token = NotificationCenter.default.addObserver(
            forName: .libraryDidChange,
            object: nil,
            queue: .main
        ) { _ in
            notificationCount.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let item = try #require(env.libraryStore.item(withID: id))
        env.playbackController.load(item, autoplay: false, savePrevious: false)
        clock.advance(by: 6)
        env.playbackController.previewScrub(to: 250)
        env.playbackController.persistCurrentPosition(force: false)
        await env.playbackController.flushPendingPersistence()

        #expect(env.libraryStore.item(withID: id)?.position == 250)
        #expect(env.queueStore.entries.first?.item.position == 250)

        await env.playbackController.setCurrentItemPlayed(true)
        #expect(env.libraryStore.item(withID: id)?.isPlayed == true)
        #expect(env.libraryStore.item(withID: id)?.position == 0)
        #expect(env.queueStore.entries.first?.item.isPlayed == true)

        // Sanitizes non-finite/negative positions and handles unknown IDs cleanly.
        env.libraryStore.applyPlaybackPatch(id: id, position: .nan)
        #expect(env.libraryStore.item(withID: id)?.position == 0)
        env.libraryStore.applyPlaybackPatch(id: id, position: -42)
        #expect(env.libraryStore.item(withID: id)?.position == 0)
        env.libraryStore.applyPlaybackPatch(id: UUID(), position: 50)

        // LibraryStore.setPlayed updates both in-memory and SQLite without broadcasting .libraryDidChange.
        await env.libraryStore.setPlayed(false, for: id)
        #expect(env.libraryStore.item(withID: id)?.isPlayed == false)
        let dbItem = try #require(try await env.dataActor.fetchAllLibraryRecords().first { $0.id == id })
        #expect(dbItem.isPlayed == false)

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            OperationQueue.main.addOperation { cont.resume() }
        }
        #expect(notificationCount.withLock { $0 } == 0)
    }

    @Test
    func rapidSkipTapsUpdatePositionImmediatelyAndCoalesceSeek() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let dataActor = LibraryDataActor(modelContainer: container)
        let fileStore = FakeFileStore()
        let clock = FakeClock(now: Date(timeIntervalSince1970: 1_000))
        let suiteName = "com.kevintram.player.skip.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let queueStore = QueueStore(dataActor: dataActor)

        let record = MediaItemRecord(
            id: UUID(),
            relativePath: "podcast.mp3",
            fingerprint: "fp-skip",
            title: "Skip Test",
            format: "MP3",
            isVideo: false,
            duration: 600,
            position: 0,
            isPlayed: false,
            artworkFile: nil,
            dateAdded: clock.now(),
            importState: .ready
        )
        let playback = PlaybackController(
            dataActor: dataActor,
            fileStore: fileStore,
            settings: SettingsStore(userDefaults: defaults),
            clock: clock,
            queueStore: queueStore
        )
        playback.load(record, autoplay: false, savePrevious: false)

        var stateChanges = 0
        playback.onPlaybackStateChanged = { stateChanges += 1 }

        // Three rapid +30s taps accumulate immediately to 90s without firing 3 separate seeks.
        playback.skipForward(seconds: 30)
        playback.skipForward(seconds: 30)
        playback.skipForward(seconds: 30)
        #expect(playback.position == 90)
        #expect(stateChanges == 0)

        // After coalesce window elapses, a single seek fires (1-2 state callbacks, never 3+ separate seeks).
        try await Task.sleep(for: .milliseconds(220))
        #expect(stateChanges >= 1 && stateChanges <= 2)
        #expect(playback.position == 90)

        // Rapid skip interrupted by setCurrentItemPlayed(true) must not wedge seeking or retain stale skip.
        playback.skipForward(seconds: 30)
        await playback.setCurrentItemPlayed(true)
        #expect(playback.position == 0)
        #expect(playback.currentItem?.isPlayed == true)
        try await Task.sleep(for: .milliseconds(160))
        #expect(playback.position == 0)

        // Rapid skip followed immediately by pause() flushes the skip cleanly.
        playback.skipForward(seconds: 30)
        let beforePause = stateChanges
        playback.pause()
        #expect(playback.position == 30)
        #expect(stateChanges >= beforePause + 1)
    }
}
