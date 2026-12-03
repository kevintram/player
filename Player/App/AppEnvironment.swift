import Foundation
import SwiftData

extension Notification.Name {
    static let libraryDidChange = Notification.Name("com.kevintram.player.libraryDidChange")
}

@MainActor
final class AppEnvironment {
    let modelContainer: ModelContainer
    let dataActor: LibraryDataActor
    let fileStore: any FileStoreProtocol
    let mediaInspector: any MediaInspectorProtocol
    let clock: any ClockProtocol
    let settings: SettingsStore
    let artworkLoader: ArtworkLoader
    let libraryStore: LibraryStore
    let importService: ImportService
    let librarySync: LibrarySync

    init(
        modelContainer: ModelContainer,
        fileStore: any FileStoreProtocol,
        mediaInspector: any MediaInspectorProtocol,
        clock: any ClockProtocol,
        settings: SettingsStore
    ) {
        self.modelContainer = modelContainer
        self.fileStore = fileStore
        self.mediaInspector = mediaInspector
        self.clock = clock
        self.settings = settings

        let sharedDataActor = LibraryDataActor(modelContainer: modelContainer)
        self.dataActor = sharedDataActor

        let artworkLoader = ArtworkLoader(fileStore: fileStore)
        self.artworkLoader = artworkLoader
        self.libraryStore = LibraryStore(
            dataActor: sharedDataActor,
            fileStore: fileStore,
            artworkLoader: artworkLoader
        )

        let notifyChange: @Sendable () -> Void = {
            Task { @MainActor in
                NotificationCenter.default.post(name: .libraryDidChange, object: nil)
            }
        }

        let importService = ImportService(
            dataActor: sharedDataActor,
            fileStore: fileStore,
            mediaInspector: mediaInspector,
            clock: clock,
            onLibraryChanged: notifyChange
        )
        self.importService = importService
        self.librarySync = LibrarySync(
            dataActor: sharedDataActor,
            fileStore: fileStore,
            importService: importService,
            clock: clock,
            onLibraryChanged: notifyChange
        )
    }

    static func live() throws -> AppEnvironment {
        let container = try Persistence.makeModelContainer()
        let fileStore = try LocalFileStore.live()
        let inspector = AVFoundationMediaInspector()
        let clock = SystemClock()
        let settings = SettingsStore()
        return AppEnvironment(
            modelContainer: container,
            fileStore: fileStore,
            mediaInspector: inspector,
            clock: clock,
            settings: settings
        )
    }
}
