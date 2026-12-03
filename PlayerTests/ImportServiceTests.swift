import Foundation
import SwiftData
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
}
