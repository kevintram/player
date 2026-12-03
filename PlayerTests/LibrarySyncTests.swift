import Foundation
import SwiftData
import Synchronization
import Testing
@testable import Player

@MainActor
struct LibrarySyncTests {
    @Test
    func importsAddedFilesIncludingSubfoldersAsFlatList() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let inspector = FakeMediaInspector()
        let clock = FakeClock()

        fileStore.seedDocumentFile(relativePath: "root-talk.mp3", fingerprint: "fp-1")
        fileStore.seedDocumentFile(relativePath: "Audiobooks/Chapter 1.m4b", fingerprint: "fp-2")
        fileStore.seedDocumentFile(relativePath: "Nested/Clips/demo.mov", fingerprint: "fp-3")
        fileStore.seedDocumentFile(relativePath: "ignored.txt", fingerprint: "fp-txt")

        inspector.setResult(.success(MediaMetadata(duration: 300, isVideo: true)), forFilename: "demo.mov")

        let importService = ImportService(
            modelContainer: container,
            fileStore: fileStore,
            mediaInspector: inspector,
            clock: clock
        )
        let sync = LibrarySync(
            modelContainer: container,
            fileStore: fileStore,
            importService: importService,
            clock: clock
        )

        let result = await sync.sync()

        #expect(result.addedIDs.count == 3)
        #expect(result.removedIDs.isEmpty)
        #expect(result.renamedIDs.isEmpty)

        let context = ModelContext(container)
        let items = try context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.count == 3)
        #expect(Set(items.map(\.relativePath)) == ["root-talk.mp3", "Audiobooks/Chapter 1.m4b", "Nested/Clips/demo.mov"])
    }

    @Test
    func preservesProgressAndQueueWhenFileIsRenamedOrMoved() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let inspector = FakeMediaInspector()
        let clock = FakeClock()

        let existing = MediaItem(
            relativePath: "old-name.m4b",
            fingerprint: "fp-same-content",
            title: "Part 2 — Trunk",
            format: "M4B",
            isVideo: false,
            duration: 10_000,
            position: 4_460,
            isPlayed: false,
            importState: .ready
        )
        container.mainContext.insert(existing)
        let queueEntry = QueueEntry(item: existing, sortIndex: 0)
        container.mainContext.insert(queueEntry)
        try container.mainContext.save()

        // User renamed & moved the file inside Files app.
        fileStore.seedDocumentFile(relativePath: "Books/renamed.m4b", fingerprint: "fp-same-content")

        let importService = ImportService(
            modelContainer: container,
            fileStore: fileStore,
            mediaInspector: inspector,
            clock: clock
        )
        let sync = LibrarySync(
            modelContainer: container,
            fileStore: fileStore,
            importService: importService,
            clock: clock
        )

        let result = await sync.sync()

        #expect(result.renamedIDs == [existing.id])
        #expect(result.addedIDs.isEmpty)
        #expect(result.removedIDs.isEmpty)

        let context = ModelContext(container)
        let items = try context.fetch(FetchDescriptor<MediaItem>())
        let updated = try #require(items.first)
        #expect(items.count == 1)
        #expect(updated.id == existing.id)
        #expect(updated.relativePath == "Books/renamed.m4b")
        #expect(updated.position == 4_460)

        let queue = try context.fetch(FetchDescriptor<QueueEntry>())
        #expect(queue.count == 1)
        #expect(queue.first?.item?.id == existing.id)
    }

    @Test
    func removesDeletedFileFromLibraryArtworkAndUpNext() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let inspector = FakeMediaInspector()
        let clock = FakeClock()

        _ = try fileStore.saveArtwork(Data([1, 2, 3]), filename: "cover.jpg")

        let gone = MediaItem(
            relativePath: "deleted.mp4",
            fingerprint: "fp-gone",
            title: "Deleted Video",
            format: "MP4",
            isVideo: true,
            duration: 900,
            position: 200,
            artworkFile: "cover.jpg",
            importState: .ready
        )
        container.mainContext.insert(gone)
        container.mainContext.insert(QueueEntry(item: gone, sortIndex: 0))
        try container.mainContext.save()

        let importService = ImportService(
            modelContainer: container,
            fileStore: fileStore,
            mediaInspector: inspector,
            clock: clock
        )
        let sync = LibrarySync(
            modelContainer: container,
            fileStore: fileStore,
            importService: importService,
            clock: clock
        )

        let result = await sync.sync()

        #expect(result.removedIDs == [gone.id])
        #expect(fileStore.savedArtworkData(for: "cover.jpg") == nil)

        let context = ModelContext(container)
        #expect(try context.fetch(FetchDescriptor<MediaItem>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<QueueEntry>()).isEmpty)
    }

    @Test
    func movesIncomingShareExtensionFilesIntoDocumentsAndImportsThem() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let inspector = FakeMediaInspector()
        let clock = FakeClock()

        let incoming1 = URL(fileURLWithPath: "/fake/AppGroup/Incoming/share-1.mp3")
        let incoming2 = URL(fileURLWithPath: "/fake/AppGroup/Incoming/share-2.m4a")
        fileStore.seedIncomingFile(url: incoming1, fingerprint: "fp-s1")
        fileStore.seedIncomingFile(url: incoming2, fingerprint: "fp-s2")

        let importService = ImportService(
            modelContainer: container,
            fileStore: fileStore,
            mediaInspector: inspector,
            clock: clock
        )
        let sync = LibrarySync(
            modelContainer: container,
            fileStore: fileStore,
            importService: importService,
            clock: clock
        )

        let result = await sync.sync()

        #expect(result.incomingAddedIDs.count == 2)
        #expect(result.addedIDs.count == 2)
        #expect(try fileStore.listIncomingFiles().isEmpty)
        #expect(fileStore.fileExists(atRelativePath: "share-1.mp3"))
        #expect(fileStore.fileExists(atRelativePath: "share-2.m4a"))
    }

    @Test
    func transientDocumentsListingErrorDoesNotWipeLibrary() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let inspector = FakeMediaInspector()
        let clock = FakeClock()

        let existing = MediaItem(
            relativePath: "keep.mp3",
            fingerprint: "fp-keep",
            title: "Keep Me",
            format: "MP3",
            isVideo: false,
            duration: 180,
            position: 90,
            importState: .ready
        )
        container.mainContext.insert(existing)
        try container.mainContext.save()

        fileStore.setListDocumentsError(FileStoreError.unreadableFile("Documents"))

        let dataActor = LibraryDataActor(modelContainer: container)
        let importService = ImportService(dataActor: dataActor, fileStore: fileStore, mediaInspector: inspector, clock: clock)
        let sync = LibrarySync(dataActor: dataActor, fileStore: fileStore, importService: importService, clock: clock)

        let result = await sync.sync()

        #expect(result.removedIDs.isEmpty)
        let context = ModelContext(container)
        #expect(try context.fetch(FetchDescriptor<MediaItem>()).count == 1)
    }

    @Test
    func purgesOrphanedPlaceholdersAndCleansBadIncomingFiles() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let inspector = FakeMediaInspector()
        let clock = FakeClock()

        // Simulate a stale placeholder left over from a crash mid-import.
        let orphan = MediaItem(
            relativePath: "",
            fingerprint: "",
            title: "Crashed Import",
            format: "MP4",
            isVideo: true,
            importState: .importing(0.4)
        )
        container.mainContext.insert(orphan)
        try container.mainContext.save()

        let badExt = URL(fileURLWithPath: "/fake/AppGroup/Incoming/bad.mkv")
        let corruptMP4 = URL(fileURLWithPath: "/fake/AppGroup/Incoming/corrupt.mp4")
        fileStore.seedIncomingFile(url: badExt, fingerprint: "fp-mkv")
        fileStore.seedIncomingFile(url: corruptMP4, fingerprint: "fp-corrupt")
        inspector.setResult(.failure(MediaInspectionError.unplayable("corrupt.mp4")), forFilename: "corrupt.mp4")

        let dataActor = LibraryDataActor(modelContainer: container)
        let importService = ImportService(dataActor: dataActor, fileStore: fileStore, mediaInspector: inspector, clock: clock)
        let sync = LibrarySync(dataActor: dataActor, fileStore: fileStore, importService: importService, clock: clock)

        let result = await sync.sync()

        #expect(result.failures.count == 2)
        #expect(try fileStore.listIncomingFiles().isEmpty)
        #expect(!fileStore.fileExists(atRelativePath: "corrupt.mp4"))

        let context = ModelContext(container)
        #expect(try context.fetch(FetchDescriptor<MediaItem>()).isEmpty)
    }

    @Test
    func coalescesConcurrentSyncCallsWithoutDuplicates() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let inspector = FakeMediaInspector()
        let clock = FakeClock()

        fileStore.seedDocumentFile(relativePath: "episode.mp3", fingerprint: "fp-ep")

        let dataActor = LibraryDataActor(modelContainer: container)
        let importService = ImportService(dataActor: dataActor, fileStore: fileStore, mediaInspector: inspector, clock: clock)
        let sync = LibrarySync(dataActor: dataActor, fileStore: fileStore, importService: importService, clock: clock)

        async let r1 = sync.sync()
        async let r2 = sync.sync()
        _ = await (r1, r2)

        let context = ModelContext(container)
        let items = try context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.count == 1)
    }

    @Test
    func localFileStoreListsSubfoldersSkipsInboxAndSymlinksWithoutDroppingSiblings() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("player-list-test-\(UUID().uuidString)", isDirectory: true)
        let docs = tempRoot.appendingPathComponent("Documents", isDirectory: true)
        let sub = docs.appendingPathComponent("Sub", isDirectory: true)
        let nested = sub.appendingPathComponent("Nested", isDirectory: true)
        let inbox = docs.appendingPathComponent("Inbox", isDirectory: true)
        let art = tempRoot.appendingPathComponent("Artwork", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: art, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        try Data("a".utf8).write(to: docs.appendingPathComponent("root.mp3"))
        try Data("b".utf8).write(to: nested.appendingPathComponent("ep1.m4a"))
        try Data("c".utf8).write(to: inbox.appendingPathComponent("handoff.mp3"))
        // A symlink pointing at Documents/Inbox inside Sub/ must not cause sibling Nested/ to be skipped.
        try FileManager.default.createSymbolicLink(
            at: sub.appendingPathComponent("00_link_to_inbox"),
            withDestinationURL: inbox
        )

        let store = try LocalFileStore(documentsURL: docs, artworkDirectoryURL: art, incomingDirectoryURL: nil)
        let listed = try store.listFilesInDocuments()
        #expect(listed == ["Sub/Nested/ep1.m4a", "root.mp3"])

        #expect(LibrarySyncResult.empty.hasChanges == false)
        #expect(LibrarySyncResult(addedIDs: [], incomingAddedIDs: [], renamedIDs: [], removedIDs: [], purgedOrphans: true, failures: []).hasChanges == true)
        #expect(LibrarySyncResult(addedIDs: [UUID()], incomingAddedIDs: [], renamedIDs: [], removedIDs: [], failures: []).hasChanges == true)
        #expect(LibrarySyncResult(addedIDs: [], incomingAddedIDs: [], renamedIDs: [], removedIDs: [], failures: [ImportFailure(filename: "x.mkv", reason: .unsupportedFormat("MKV"))]).hasChanges == false)
    }

    @Test
    func syncCoalescesLibraryChangedNotificationsWhenDiscoveringManyFiles() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let inspector = FakeMediaInspector()
        let clock = FakeClock()

        for idx in 1...15 {
            fileStore.seedDocumentFile(relativePath: "doc-\(idx).mp3", fingerprint: "fp-doc-\(idx)")
        }
        for idx in 1...5 {
            let incoming = URL(fileURLWithPath: "/fake/AppGroup/Incoming/inc-\(idx).m4a")
            fileStore.seedIncomingFile(url: incoming, fingerprint: "fp-inc-\(idx)")
        }

        let notifyCount = Mutex(0)
        let dataActor = LibraryDataActor(modelContainer: container)
        let importService = ImportService(
            dataActor: dataActor,
            fileStore: fileStore,
            mediaInspector: inspector,
            clock: clock,
            onLibraryChanged: { notifyCount.withLock { $0 += 1 } }
        )
        let sync = LibrarySync(
            dataActor: dataActor,
            fileStore: fileStore,
            importService: importService,
            clock: clock,
            onLibraryChanged: { notifyCount.withLock { $0 += 1 } },
            notifyInterval: .seconds(10)
        )

        let result = await sync.sync()
        #expect(result.addedIDs.count == 20)
        #expect(result.incomingAddedIDs.count == 5)
        // With notifyInterval > pass duration, all 20 discovered files coalesce into 1 reload notification.
        #expect(notifyCount.withLock { $0 } == 1)
    }
}
