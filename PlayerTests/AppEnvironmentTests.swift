import Foundation
import SwiftData
import Testing
@testable import Player

@MainActor
struct AppEnvironmentTests {
    @Test
    func environmentWiresFakesAndSwiftDataStore() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let inspector = FakeMediaInspector()
        let clock = FakeClock(now: Date(timeIntervalSince1970: 1_000))
        let suiteName = "com.kevintram.player.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SettingsStore(userDefaults: defaults)
        let env = AppEnvironment(
            modelContainer: container,
            fileStore: fileStore,
            mediaInspector: inspector,
            clock: clock,
            settings: settings
        )

        let item = MediaItem(
            relativePath: "episode.m4b",
            fingerprint: "fp-1",
            title: "Part 2 — Trunk",
            format: "M4B",
            isVideo: false,
            duration: 3600,
            position: 120,
            isPlayed: false,
            dateAdded: env.clock.now(),
            importState: .ready
        )
        env.modelContainer.mainContext.insert(item)
        let entry = QueueEntry(item: item, sortIndex: 0)
        env.modelContainer.mainContext.insert(entry)
        try env.modelContainer.mainContext.save()

        let fetchedItems = try env.modelContainer.mainContext.fetch(FetchDescriptor<MediaItem>())
        let fetchedQueue = try env.modelContainer.mainContext.fetch(FetchDescriptor<QueueEntry>())

        #expect(fetchedItems.count == 1)
        #expect(fetchedItems.first?.title == "Part 2 — Trunk")
        #expect(fetchedItems.first?.importState == .ready)
        #expect(fetchedQueue.count == 1)
        #expect(fetchedQueue.first?.item?.id == item.id)

        env.settings.playbackSpeed = 1.5
        env.settings.nowPlayingItemID = item.id
        #expect(env.settings.playbackSpeed == 1.5)
        #expect(env.settings.nowPlayingItemID == item.id)

        let metadata = try await env.mediaInspector.inspect(url: env.fileStore.mediaURL(forRelativePath: "episode.m4b"))
        #expect(metadata.duration == 120)
    }

    @Test
    func persistenceCreatesStoreInApplicationSupportNotDocuments() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlayerTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let appSupport = tempRoot.appendingPathComponent("Application Support", isDirectory: true)
        let container = try Persistence.makeModelContainer(inMemory: false, applicationSupportURL: appSupport)

        let storeURL = appSupport.appendingPathComponent("Player.store")
        #expect(FileManager.default.fileExists(atPath: storeURL.path))
        _ = container
    }
}
