import Foundation

enum AppGroup {
    static let identifier = "group.com.kevintram.player"
    static let incomingFolderName = "Incoming"

    static func incomingDirectoryURL(
        identifier: String = identifier,
        fileManager: FileManager = .default
    ) -> URL? {
        fileManager
            .containerURL(forSecurityApplicationGroupIdentifier: identifier)?
            .appendingPathComponent(incomingFolderName, isDirectory: true)
    }
}
