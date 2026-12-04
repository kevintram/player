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
        let url3 = URL(fileURLWithPath: "/picker/cancel-3.mp3")
        let url4 = URL(fileURLWithPath: "/picker/cancel-4.mp3")
        let url5 = URL(fileURLWithPath: "/picker/cancel-5.mp3")
        for (idx, url) in [url1, url2, url3, url4, url5].enumerated() {
            fileStore.seedSourceFile(url: url, fingerprint: "fp-c\(idx + 1)")
            fileStore.setCopyStartHook({
                try await Task.sleep(for: .seconds(5))
            }, forFilename: url.lastPathComponent)
        }

        let importTask = Task {
            await service.importFiles(urls: [url1, url2, url3, url4, url5])
        }
        // Wait until all 5 placeholders are inserted, then cancel mid-copy.
        for _ in 0..<50 {
            if (try? await dataActor.fetchAllLibraryRecords().count) == 5 {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        importTask.cancel()
        let result = await importTask.value

        #expect(result.importedIDs.isEmpty)
        #expect(try await dataActor.fetchAllLibraryRecords().isEmpty)
        #expect(clearedIDs.withLock { $0.count } == 5)
        let snapshot = await service.activeSnapshot()
        #expect(snapshot.itemIDs.isEmpty)
        #expect(snapshot.fingerprints.isEmpty)
        #expect(snapshot.relativePaths.isEmpty)
    }

    @Test
    func importsConcurrentlyWithinBoundedWorkersAndDeduplicatesInFlight() async throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = FakeFileStore()
        let inspector = FakeMediaInspector()
        let clock = FakeClock()
        let dataActor = LibraryDataActor(modelContainer: container)

        struct BarrierState {
            var active = 0
            var peak = 0
            var reachedConcurrency = false
            var waiters: [CheckedContinuation<Void, Never>] = []
        }
        let barrier = Mutex(BarrierState())

        var urls: [URL] = []
        // Put duplicate fingerprint on files 1 and 2 (same initial wave) so file 2 hits in-flight dedupe
        // while file 1 is paused mid-copy (before SQLite finalization).
        for idx in 1...6 {
            let url = URL(fileURLWithPath: "/picker/par-\(idx).mp3")
            let fp = (idx == 2) ? "fp-par-1" : "fp-par-\(idx)"
            fileStore.seedSourceFile(url: url, fingerprint: fp)
            fileStore.setCopyStartHook({
                let shouldWait = barrier.withLock { s -> Bool in
                    s.active += 1
                    s.peak = max(s.peak, s.active)
                    if s.active >= 2 {
                        s.reachedConcurrency = true
                        let toResume = s.waiters
                        s.waiters.removeAll()
                        for cont in toResume {
                            cont.resume()
                        }
                        return false
                    }
                    return !s.reachedConcurrency
                }
                if shouldWait {
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        let resumeNow = barrier.withLock { s -> Bool in
                            if s.reachedConcurrency {
                                return true
                            }
                            s.waiters.append(cont)
                            return false
                        }
                        if resumeNow {
                            cont.resume()
                        }
                    }
                }
                defer { barrier.withLock { $0.active -= 1 } }
            }, forFilename: url.lastPathComponent)
            urls.append(url)
        }

        let service = ImportService(
            dataActor: dataActor,
            fileStore: fileStore,
            mediaInspector: inspector,
            clock: clock,
            maxConcurrentImports: 3
        )

        let result = await service.importFiles(urls: urls)
        #expect(result.importedIDs.count == 5)
        #expect(result.skippedDuplicates == 1)
        #expect(result.failures.isEmpty)

        let peak = barrier.withLock { $0.peak }
        #expect(peak >= 2 && peak <= 3)

        let snapshot = await service.activeSnapshot()
        #expect(snapshot.itemIDs.isEmpty)
        #expect(snapshot.fingerprints.isEmpty)
        #expect(snapshot.relativePaths.isEmpty)
    }

    @Test
    func deferredImportShowsPlaceholdersImmediatelyAndMovesStagedFilesWithoutDoubleCopy() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("player-deferred-\(UUID().uuidString)", isDirectory: true)
        let docs = tempRoot.appendingPathComponent("Documents", isDirectory: true)
        let art = tempRoot.appendingPathComponent("Artwork", isDirectory: true)
        let staging = tempRoot.appendingPathComponent("Staging", isDirectory: true)
        let external = tempRoot.appendingPathComponent("External", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let container = try Persistence.makeModelContainer(inMemory: true)
        let fileStore = try LocalFileStore(documentsURL: docs, artworkDirectoryURL: art, incomingDirectoryURL: nil)
        let inspector = FakeMediaInspector()
        inspector.setDefaultResult(.success(MediaMetadata(title: "Clip", duration: 120, isVideo: true)))
        let clock = FakeClock()
        let dataActor = LibraryDataActor(modelContainer: container)

        let service = ImportService(
            dataActor: dataActor,
            fileStore: fileStore,
            mediaInspector: inspector,
            clock: clock
        )

        let payload = Data(repeating: 0x42, count: 128 * 1024)
        let staged1 = staging.appendingPathComponent("clip-1.mp4")
        let stagedDup = staging.appendingPathComponent("clip-dup.mp4")
        let stagedBad = staging.appendingPathComponent("clip-bad.mkv")
        let sawPlaceholdersBeforePrepareFinished = Mutex(false)

        // Gate failure/unsupported workers until source 0 observes all 4 placeholders in SQLite.
        struct GateState {
            var opened = false
            var waiters: [CheckedContinuation<Void, Never>] = []
        }
        let gate = Mutex(GateState())
        @Sendable func waitForGate() async {
            await withCheckedContinuation { cont in
                let openNow = gate.withLock { s -> Bool in
                    if s.opened { return true }
                    s.waiters.append(cont)
                    return false
                }
                if openNow { cont.resume() }
            }
        }
        @Sendable func openGate() {
            let waiters = gate.withLock { s -> [CheckedContinuation<Void, Never>] in
                s.opened = true
                let w = s.waiters
                s.waiters.removeAll()
                return w
            }
            for cont in waiters { cont.resume() }
        }

        let sources = [
            DeferredImportSource(
                suggestedFilename: "Clip 1",
                format: .mov,
                fallbackTitle: "Clip 1"
            ) { onProgress in
                let count = (try? await dataActor.fetchAllLibraryRecords().count) ?? 0
                if count == 4 {
                    sawPlaceholdersBeforePrepareFinished.withLock { $0 = true }
                }
                openGate()
                onProgress(0.5)
                try payload.write(to: staged1)
                return staged1
            },
            DeferredImportSource(
                suggestedFilename: "Clip Dup",
                format: .mov,
                fallbackTitle: "Clip Dup"
            ) { _ in
                await waitForGate()
                try payload.write(to: stagedDup)
                return stagedDup
            },
            DeferredImportSource(
                suggestedFilename: "Broken Video",
                format: .mov,
                fallbackTitle: "Broken Video"
            ) { _ in
                await waitForGate()
                throw FileStoreError.iCloudDownloadFailed("Broken Video")
            },
            DeferredImportSource(
                suggestedFilename: "Bad Container",
                format: .mov,
                fallbackTitle: "Bad Container"
            ) { _ in
                await waitForGate()
                try payload.write(to: stagedBad)
                return stagedBad
            }
        ]

        let result = await service.importDeferredSources(sources)
        #expect(sawPlaceholdersBeforePrepareFinished.withLock { $0 })
        #expect(result.importedIDs.count == 1)
        #expect(result.skippedDuplicates == 1)
        #expect(result.failures == [
            ImportFailure(filename: "Broken Video", reason: .iCloudDownloadFailed),
            ImportFailure(filename: "clip-bad.mkv", reason: .unsupportedFormat("MKV"))
        ])

        // Staged files must have been moved (not copied) or cleaned up on duplicate/unsupported.
        #expect(!FileManager.default.fileExists(atPath: staged1.path))
        #expect(!FileManager.default.fileExists(atPath: stagedDup.path))
        #expect(!FileManager.default.fileExists(atPath: stagedBad.path))

        let records = try await dataActor.fetchAllLibraryRecords()
        #expect(records.count == 1)
        #expect(records.first?.format == "MP4")
        let importedPath = try #require(records.first?.relativePath)
        #expect(fileStore.fileExists(atRelativePath: importedPath))

        // Verify coordinated external import clones/copies once and preserves source while skipping duplicates.
        let externalFile = external.appendingPathComponent("external.mp4")
        let uniquePayload = Data(repeating: 0x7A, count: 64 * 1024)
        try uniquePayload.write(to: externalFile)

        let firstExternal = await service.importFiles(urls: [externalFile])
        #expect(firstExternal.importedIDs.count == 1)
        #expect(FileManager.default.fileExists(atPath: externalFile.path))

        let duplicateExternal = await service.importFiles(urls: [externalFile])
        #expect(duplicateExternal.importedIDs.isEmpty)
        #expect(duplicateExternal.skippedDuplicates == 1)
    }

    @Test
    func localFileStoreStreamCopyCloneNormalizationCollisionsAndPhotoNameSanitization() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("player-lfs-\(UUID().uuidString)", isDirectory: true)
        let docs = tempRoot.appendingPathComponent("Documents", isDirectory: true)
        let art = tempRoot.appendingPathComponent("Artwork", isDirectory: true)
        let incoming = tempRoot.appendingPathComponent("Incoming", isDirectory: true)
        let srcDir = tempRoot.appendingPathComponent("Source", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fileStore = try LocalFileStore(documentsURL: docs, artworkDirectoryURL: art, incomingDirectoryURL: incoming)

        // 1. Multi-chunk 5 MB stagedStreamCopy emits intermediate progress + 1.0 and leaves no hidden files.
        let largeSource = srcDir.appendingPathComponent("big.mp4")
        let largeData = Data(repeating: 0xAB, count: 5 * 1024 * 1024)
        try largeData.write(to: largeSource)
        let streamTicks = Mutex<[Double]>([])
        let streamedName = try fileStore.stagedStreamCopy(
            from: largeSource,
            sanitizedFilename: "big.mp4",
            isCancelled: { false },
            onProgress: { p in streamTicks.withLock { $0.append(p) } }
        )
        #expect(streamedName == "big.mp4")
        #expect(try Data(contentsOf: fileStore.mediaURL(forRelativePath: streamedName)).count == largeData.count)
        let ticks = streamTicks.withLock { $0 }
        #expect(ticks.first == 0)
        #expect(ticks.last == 1.0)
        #expect(ticks.count >= 4)

        // Mid-copy cancellation throws CancellationError and cleans up hidden staging file.
        let cancelAfterFirst = Mutex(false)
        #expect(throws: CancellationError.self) {
            _ = try fileStore.stagedStreamCopy(
                from: largeSource,
                sanitizedFilename: "cancelled.mp4",
                isCancelled: { cancelAfterFirst.withLock { $0 } },
                onProgress: { p in
                    if p > 0 { cancelAfterFirst.withLock { $0 = true } }
                }
            )
        }
        let docContentsAfterCancel = try FileManager.default.contentsOfDirectory(atPath: docs.path)
        #expect(!docContentsAfterCancel.contains(where: { $0.hasPrefix(".player-import-") }))

        // 2. Read-only (0o444) source cloned via importFileIntoDocuments gets normalized to 0o644 and deletes cleanly.
        let readOnlySource = srcDir.appendingPathComponent("locked.mp4")
        try Data("readonly-media-bytes".utf8).write(to: readOnlySource)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: readOnlySource.path)
        let cloneDisp = try await fileStore.importFileIntoDocuments(
            from: readOnlySource,
            preferredFilename: "locked.mp4",
            moveIfPossible: false,
            shouldImport: { _ in true },
            onProgress: { _ in }
        )
        guard case .imported(let clonedPath, _) = cloneDisp else {
            Issue.record("Expected imported disposition")
            return
        }
        let clonedAttrs = try FileManager.default.attributesOfItem(atPath: fileStore.mediaURL(forRelativePath: clonedPath).path)
        let posix = clonedAttrs[.posixPermissions] as? Int
        #expect(posix == 0o644)
        try fileStore.deleteFile(atRelativePath: clonedPath)
        #expect(!fileStore.fileExists(atRelativePath: clonedPath))

        // 3. Concurrent filename collisions produce 4 distinct files without overwriting.
        var collisionSources: [URL] = []
        for idx in 1...4 {
            let url = srcDir.appendingPathComponent("src-\(idx).mp4")
            try Data("payload-\(idx)".utf8).write(to: url)
            collisionSources.append(url)
        }
        let importedPaths = try await withThrowingTaskGroup(of: String.self) { group in
            for url in collisionSources {
                group.addTask {
                    let disp = try await fileStore.importFileIntoDocuments(
                        from: url,
                        preferredFilename: "same.mp4",
                        moveIfPossible: false,
                        shouldImport: { _ in true },
                        onProgress: { _ in }
                    )
                    guard case .imported(let path, _) = disp else {
                        throw FileStoreError.unreadableFile("same.mp4")
                    }
                    return path
                }
            }
            var paths: [String] = []
            for try await p in group { paths.append(p) }
            return paths
        }
        #expect(Set(importedPaths) == ["same.mp4", "same 2.mp4", "same 3.mp4", "same 4.mp4"])

        // 4. Stale hidden staging cleanup removes old hidden files and preserves visible files.
        let staleDocStaging = docs.appendingPathComponent(".player-import-stale")
        let staleIncomingStaging = incoming.appendingPathComponent(".staging-stale")
        try Data("stale".utf8).write(to: staleDocStaging)
        try Data("stale".utf8).write(to: staleIncomingStaging)
        fileStore.cleanStaleStagingFiles(olderThan: Date().addingTimeInterval(60))
        #expect(!FileManager.default.fileExists(atPath: staleDocStaging.path))
        #expect(!FileManager.default.fileExists(atPath: staleIncomingStaging.path))
        #expect(fileStore.fileExists(atRelativePath: "same.mp4"))

        // 5. PhotoStagingHelper handles empty, whitespace, dot-only, and dotted titles safely.
        let movURL = URL(fileURLWithPath: "/tmp/export.mov")
        #expect(PhotoStagingHelper.normalizedSuggestedName(nil, fallbackIndex: 2) == "Video 2")
        #expect(PhotoStagingHelper.normalizedSuggestedName("", fallbackIndex: 2) == "Video 2")
        #expect(PhotoStagingHelper.normalizedSuggestedName("   ", fallbackIndex: 2) == "Video 2")
        #expect(PhotoStagingHelper.normalizedSuggestedName("...", fallbackIndex: 2) == "Video 2")
        #expect(PhotoStagingHelper.buildFilename(suggestedName: "...", tempURL: movURL) == "Video 1.mov")
        #expect(PhotoStagingHelper.buildFilename(suggestedName: "   ", tempURL: movURL) == "Video 1.mov")
        #expect(PhotoStagingHelper.cleanFallbackTitle(from: "My.Vacation.Trip") == "My.Vacation.Trip")
        #expect(PhotoStagingHelper.cleanFallbackTitle(from: "My.Vacation.mp4") == "My.Vacation")
    }
}
