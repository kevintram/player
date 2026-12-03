import Foundation
import SwiftData
import Synchronization
import Testing
@testable import Player

@MainActor
struct ImportServiceTests {
    @Test
    func imports20FilesAtOnce() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let inspector = FakeMediaInspector()
        let clock = FakeClock(now: Date(timeIntervalSince1970: 10_000))

        var urls: [URL] = []
        for index in 1...20 {
            let filename = String(format: "Episode %02d.mp3", index)
            let url = URL(fileURLWithPath: "/picker/\(filename)")
            fileStore.seedSourceFile(url: url, fingerprint: "fp-\(index)")
            inspector.setResult(
                .success(MediaMetadata(title: "Title \(index)", duration: Double(index * 60), isVideo: false)),
                forFilename: filename
            )
            urls.append(url)
        }

        let service = ImportService(
            modelContainer: container,
            fileStore: fileStore,
            mediaInspector: inspector,
            clock: clock
        )

        let result = await service.importFiles(urls: urls)

        #expect(result.importedIDs.count == 20)
        #expect(result.skippedDuplicates == 0)
        #expect(result.failures.isEmpty)

        let context = ModelContext(container)
        let items = try context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.count == 20)
        #expect(items.allSatisfy { $0.importState == .ready && $0.format == "MP3" })
    }

    @Test
    func skipsDuplicatesInExistingLibraryAndWithinSameBatch() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let inspector = FakeMediaInspector()
        let clock = FakeClock()

        let existing = MediaItem(
            relativePath: "existing.m4b",
            fingerprint: "fp-existing",
            title: "Existing Book",
            format: "M4B",
            isVideo: false,
            duration: 3600,
            importState: .ready
        )
        container.mainContext.insert(existing)
        try container.mainContext.save()

        let dupOfExisting = URL(fileURLWithPath: "/picker/copy-of-existing.m4b")
        let fresh1 = URL(fileURLWithPath: "/picker/fresh-a.mp4")
        let fresh1Dup = URL(fileURLWithPath: "/picker/fresh-b.mp4")

        fileStore.seedSourceFile(url: dupOfExisting, fingerprint: "fp-existing")
        fileStore.seedSourceFile(url: fresh1, fingerprint: "fp-fresh")
        fileStore.seedSourceFile(url: fresh1Dup, fingerprint: "fp-fresh")
        inspector.setDefaultResult(.success(MediaMetadata(duration: 500, isVideo: true)))

        let service = ImportService(
            modelContainer: container,
            fileStore: fileStore,
            mediaInspector: inspector,
            clock: clock
        )

        let result = await service.importFiles(urls: [dupOfExisting, fresh1, fresh1Dup])

        #expect(result.importedIDs.count == 1)
        #expect(result.skippedDuplicates == 2)
        #expect(result.failures.isEmpty)

        let context = ModelContext(container)
        let items = try context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.count == 2)
    }

    @Test
    func rejectsUnsupportedFormatAndCollectsPartialFailures() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let inspector = FakeMediaInspector()
        let clock = FakeClock()

        let mkv = URL(fileURLWithPath: "/picker/movie.mkv")
        let good1 = URL(fileURLWithPath: "/picker/lecture.m4a")
        let failCopy = URL(fileURLWithPath: "/picker/cloud.mp4")
        let unplayable = URL(fileURLWithPath: "/picker/corrupt.mov")
        let good2 = URL(fileURLWithPath: "/picker/notes.wav")

        fileStore.seedSourceFile(url: good1, fingerprint: "fp-good-1")
        fileStore.seedSourceFile(url: failCopy, fingerprint: "fp-cloud")
        fileStore.setCopyFailure(FileStoreError.iCloudDownloadFailed("cloud.mp4"), forFilename: "cloud.mp4")
        fileStore.seedSourceFile(url: unplayable, fingerprint: "fp-corrupt")
        inspector.setResult(.failure(MediaInspectionError.unplayable("corrupt.mov")), forFilename: "corrupt.mov")
        fileStore.seedSourceFile(url: good2, fingerprint: "fp-good-2")

        let service = ImportService(
            modelContainer: container,
            fileStore: fileStore,
            mediaInspector: inspector,
            clock: clock
        )

        let result = await service.importFiles(urls: [mkv, good1, failCopy, unplayable, good2])

        #expect(result.importedIDs.count == 2)
        #expect(result.failures.count == 3)
        #expect(result.failures.contains(ImportFailure(filename: "movie.mkv", reason: .unsupportedFormat("MKV"))))
        #expect(result.failures.contains(ImportFailure(filename: "cloud.mp4", reason: .iCloudDownloadFailed)))
        #expect(result.failures.contains(ImportFailure(filename: "corrupt.mov", reason: .unreadableFile)))

        // Corrupt file must have been cleaned up from Documents/
        #expect(!fileStore.fileExists(atRelativePath: "corrupt.mov"))

        let context = ModelContext(container)
        let items = try context.fetch(FetchDescriptor<MediaItem>())
        #expect(items.count == 2)
        #expect(Set(items.map(\.format)) == ["M4A", "WAV"])
    }

    @Test
    func extractsTitleFallbackDurationAndSavesArtworkJPEG() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let inspector = FakeMediaInspector()
        let clock = FakeClock()

        let url = URL(fileURLWithPath: "/picker/Studio notes 03.m4a")
        let fakeJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0])
        fileStore.seedSourceFile(url: url, fingerprint: "fp-art")
        inspector.setResult(
            .success(MediaMetadata(title: nil, duration: 245.5, isVideo: false, artworkData: fakeJPEG)),
            forFilename: "Studio notes 03.m4a"
        )

        let service = ImportService(
            modelContainer: container,
            fileStore: fileStore,
            mediaInspector: inspector,
            clock: clock
        )

        let result = await service.importFiles(urls: [url])
        let importedID = try #require(result.importedIDs.first)

        let context = ModelContext(container)
        let items = try context.fetch(FetchDescriptor<MediaItem>())
        let item = try #require(items.first { $0.id == importedID })

        #expect(item.title == "Studio notes 03")
        #expect(item.format == "M4A")
        #expect(item.duration == 245.5)
        let artworkFile = try #require(item.artworkFile)
        #expect(artworkFile.hasSuffix(".jpg"))
        #expect(fileStore.savedArtworkData(for: artworkFile) == fakeJPEG)
    }

    @Test
    func transientImportProgressStreamsInMemoryAndSurvivesMidImportReload() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let inspector = FakeMediaInspector()
        let clock = FakeClock(now: Date(timeIntervalSince1970: 10_000))
        let dataActor = LibraryDataActor(modelContainer: container)
        let store = LibraryStore(dataActor: dataActor, fileStore: fileStore, artworkLoader: ArtworkLoader(fileStore: fileStore))

        // Seed a ready item so we can verify search cache stays valid during transient progress ticks.
        let readyID = UUID()
        try await dataActor.insertReadyItem(
            id: readyID,
            relativePath: "ready.mp3",
            fingerprint: "fp-ready",
            title: "Existing Episode",
            format: "MP3",
            isVideo: false,
            duration: 300,
            artworkFile: nil,
            dateAdded: clock.now().addingTimeInterval(-10)
        )

        // 1. Verify LibraryStore transient progress overlay lifecycle, pruning, and cache preservation.
        let placeholderID = UUID()
        let deletedID = UUID()
        let failedID = UUID()
        try await dataActor.insertPlaceholders([
            PlaceholderSeed(
                id: placeholderID,
                relativePath: "",
                fingerprint: "",
                title: "Large Episode",
                format: "MP3",
                isVideo: false,
                dateAdded: clock.now(),
                importState: .waiting
            ),
            PlaceholderSeed(
                id: deletedID,
                relativePath: "",
                fingerprint: "",
                title: "Cancelled",
                format: "MP3",
                isVideo: false,
                dateAdded: clock.now().addingTimeInterval(-1),
                importState: .waiting
            ),
            PlaceholderSeed(
                id: failedID,
                relativePath: "",
                fingerprint: "",
                title: "Failed",
                format: "MP3",
                isVideo: false,
                dateAdded: clock.now().addingTimeInterval(-2),
                importState: .failed("broken")
            )
        ])

        // Progress arriving before initial reload is retained and applied on reload; .failed is not overwritten.
        store.applyTransientImportProgress(id: placeholderID, progress: 0.25)
        store.applyTransientImportProgress(id: deletedID, progress: 0.3)
        store.applyTransientImportProgress(id: failedID, progress: 0.5)
        await store.reload()
        #expect(store.item(withID: placeholderID)?.importState == .importing(0.25))
        #expect(store.item(withID: deletedID)?.importState == .importing(0.3))
        #expect(store.item(withID: failedID)?.importState == .failed("broken"))

        // Warm search cache, then emit progress and verify search cache is NOT invalidated.
        #expect(store.items(matching: "existing").map(\.id) == [readyID])
        #expect(store.hasCachedSearchEntriesForTesting)
        store.applyTransientImportProgress(id: placeholderID, progress: 0.65)
        store.applyTransientImportProgress(id: placeholderID, progress: 0.4)
        #expect(store.item(withID: placeholderID)?.importState == .importing(0.65))
        #expect(store.hasCachedSearchEntriesForTesting)

        // Active reload deletion: even if a progress tick arrives mid-reload for a previously loaded item,
        // deleting it in SQLite prunes its transient progress entry.
        store.beforeReload = { [weak store] in
            store?.applyTransientImportProgress(id: deletedID, progress: 0.45)
        }
        try await dataActor.deleteItem(id: deletedID)
        await store.reload()
        store.beforeReload = nil
        #expect(store.item(withID: placeholderID)?.importState == .importing(0.65))
        #expect(store.item(withID: deletedID) == nil)
        #expect(store.transientImportProgressCountForTesting == 1)

        // Explicit clear blocks late out-of-order ticks from resurrecting ghost entries.
        store.clearTransientImportProgress(id: deletedID)
        store.applyTransientImportProgress(id: deletedID, progress: 0.8)
        #expect(store.transientImportProgressCountForTesting == 1)

        // Finalizing to .ready clears transient overlay and ignores late progress ticks.
        try await dataActor.finalizeImport(
            id: placeholderID,
            relativePath: "large.mp3",
            fingerprint: "fp-large",
            title: "Large Episode",
            isVideo: false,
            duration: 600,
            artworkFile: nil
        )
        await store.reload()
        #expect(store.item(withID: placeholderID)?.importState == .ready)
        #expect(store.transientImportProgressCountForTesting == 0)
        store.applyTransientImportProgress(id: placeholderID, progress: 0.9)
        #expect(store.item(withID: placeholderID)?.importState == .ready)
        #expect(store.transientImportProgressCountForTesting == 0)

        // 2. Verify ImportService throttles high-frequency copy ticks (no duplicate 0.0, throttled intermediates, exact 1.0 + nil clear).
        let libraryChanges = Mutex(0)
        let progressEvents = Mutex<[(UUID, Double?)]>([])
        let service = ImportService(
            dataActor: dataActor,
            fileStore: fileStore,
            mediaInspector: inspector,
            clock: clock,
            onLibraryChanged: { libraryChanges.withLock { $0 += 1 } },
            onImportProgress: { id, progress in
                progressEvents.withLock { $0.append((id, progress)) }
            },
            structuralNotifyInterval: .seconds(10),
            progressMinInterval: .milliseconds(50)
        )

        let burstURL = URL(fileURLWithPath: "/picker/burst.mp3")
        fileStore.seedSourceFile(url: burstURL, fingerprint: "fp-burst")
        // 40 rapid ticks (including duplicate 0.0 and tiny 0.002 deltas) within ~0ms.
        let burstSteps = [0.0, 0.001, 0.002] + stride(from: 0.02, through: 0.98, by: 0.025).map { $0 } + [1.0, 1.0]
        fileStore.setCopyProgressSteps(burstSteps, forFilename: "burst.mp3")

        let burstResult = await service.importFiles(urls: [burstURL])
        let burstID = try #require(burstResult.importedIDs.first)
        let burstTicks = progressEvents.withLock { $0 }.filter { $0.0 == burstID }
        // Expected: initial 0.0, one throttled intermediate (first >= 0.005), 1.0 completion, and final nil clear.
        let numericTicks = burstTicks.compactMap(\.1)
        #expect(numericTicks.first == 0.0)
        #expect(numericTicks.last == 1.0)
        #expect(numericTicks.count == 3)
        #expect(burstTicks.last?.1 == nil)
        // Only 2 structural notifications: batched placeholder insert + final flush.
        #expect(libraryChanges.withLock { $0 } == 2)

        // 3. Verify trailing-edge structural flush fires while a subsequent slow file is still copying.
        let trailingChanges = Mutex(0)
        let trailingService = ImportService(
            dataActor: dataActor,
            fileStore: fileStore,
            mediaInspector: inspector,
            clock: clock,
            onLibraryChanged: { trailingChanges.withLock { $0 += 1 } },
            structuralNotifyInterval: .milliseconds(30)
        )

        let fastURL = URL(fileURLWithPath: "/picker/fast.mp3")
        let slowURL = URL(fileURLWithPath: "/picker/slow.mp4")
        fileStore.seedSourceFile(url: fastURL, fingerprint: "fp-fast")
        fileStore.seedSourceFile(url: slowURL, fingerprint: "fp-slow")

        let observedDuringSlowCopy = Mutex(0)
        fileStore.setCopyStartHook({
            // Sleep longer than structuralNotifyInterval (30ms) while slow.mp4 is copying.
            try await Task.sleep(for: .milliseconds(90))
            observedDuringSlowCopy.withLock { $0 = trailingChanges.withLock { $0 } }
        }, forFilename: "slow.mp4")

        let trailingResult = await trailingService.importFiles(urls: [fastURL, slowURL])
        #expect(trailingResult.importedIDs.count == 2)
        // Notify #1 = placeholder insert; Notify #2 = trailing flush for fast.mp3 BEFORE slow.mp4 finishes.
        #expect(observedDuringSlowCopy.withLock { $0 } >= 2)
    }

    @Test
    func cancellingBatchImportDeletesRemainingPlaceholdersAndClearsTransientProgress() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let inspector = FakeMediaInspector()
        let clock = FakeClock()
        let dataActor = LibraryDataActor(modelContainer: container)

        let clearedIDs = Mutex(Set<UUID>())
        let service = ImportService(
            dataActor: dataActor,
            fileStore: fileStore,
            mediaInspector: inspector,
            clock: clock,
            onImportProgress: { id, progress in
                if progress == nil {
                    clearedIDs.withLock { _ = $0.insert(id) }
                }
            }
        )

        let url1 = URL(fileURLWithPath: "/picker/cancel-1.mp3")
        let url2 = URL(fileURLWithPath: "/picker/cancel-2.mp3")
        fileStore.seedSourceFile(url: url1, fingerprint: "fp-c1")
        fileStore.seedSourceFile(url: url2, fingerprint: "fp-c2")
        fileStore.setCopyStartHook({
            try await Task.sleep(for: .seconds(5))
        }, forFilename: "cancel-1.mp3")

        let importTask = Task {
            await service.importFiles(urls: [url1, url2])
        }
        // Wait until placeholders are inserted, then cancel mid-copy.
        for _ in 0..<50 {
            if (try? await dataActor.fetchAllLibraryRecords().count) == 2 {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        importTask.cancel()
        let result = await importTask.value

        #expect(result.importedIDs.isEmpty)
        #expect(try await dataActor.fetchAllLibraryRecords().isEmpty)
        #expect(clearedIDs.withLock { $0.count } == 2)
    }
}
