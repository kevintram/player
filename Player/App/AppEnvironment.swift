import Foundation
import SwiftData

@MainActor
final class AppEnvironment {
    let modelContainer: ModelContainer
    let fileStore: any FileStoreProtocol
    let mediaInspector: any MediaInspectorProtocol
    let clock: any ClockProtocol
    let settings: SettingsStore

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
