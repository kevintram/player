import Foundation
import SwiftData

enum Persistence {
    static var schema: Schema {
        Schema([MediaItem.self, QueueEntry.self])
    }

    static func makeModelContainer(
        inMemory: Bool = false,
        applicationSupportURL: URL? = nil
    ) throws -> ModelContainer {
        if inMemory {
            let configuration = ModelConfiguration(
                "in-memory-\(UUID().uuidString)",
                schema: schema,
                isStoredInMemoryOnly: true,
                cloudKitDatabase: .none
            )
            return try ModelContainer(for: schema, configurations: [configuration])
        }

        let fileManager = FileManager.default
        let baseURL: URL
        if let applicationSupportURL {
            baseURL = applicationSupportURL
        } else {
            baseURL = try fileManager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
        }

        try fileManager.createDirectory(at: baseURL, withIntermediateDirectories: true)
        let storeURL = baseURL.appendingPathComponent("Player.store")
        let configuration = ModelConfiguration(
            schema: schema,
            url: storeURL,
            cloudKitDatabase: .none
        )
        return try ModelContainer(for: schema, configurations: [configuration])
    }
}
