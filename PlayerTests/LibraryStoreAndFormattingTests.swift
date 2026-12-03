import Foundation
import Testing
@testable import Player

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
}
