import Foundation

protocol ClockProtocol: Sendable {
    func now() -> Date
}

struct MediaMetadata: Equatable, Sendable {
    let title: String?
    let duration: Double
    let isVideo: Bool
    let artworkData: Data?

    init(
        title: String? = nil,
        duration: Double = 0,
        isVideo: Bool = false,
        artworkData: Data? = nil
    ) {
        self.title = title
        self.duration = duration
        self.isVideo = isVideo
        self.artworkData = artworkData
    }
}

enum MediaInspectionError: Error, LocalizedError, Equatable, Sendable {
    case unplayable(String)

    var errorDescription: String? {
        switch self {
        case .unplayable(let name):
            return "“\(name)” can’t be played."
        }
    }
}

protocol MediaInspectorProtocol: Sendable {
    func inspect(url: URL) async throws -> MediaMetadata
}

enum FileStoreError: Error, LocalizedError, Equatable, Sendable {
    case unreadableFile(String)
    case notEnoughStorage
    case iCloudDownloadFailed(String)
    case invalidPath(String)

    var errorDescription: String? {
        switch self {
        case .unreadableFile(let name):
            return "Couldn’t read “\(name)”."
        case .notEnoughStorage:
            return "Not enough storage space available."
        case .iCloudDownloadFailed(let name):
            return "Couldn’t download “\(name)” from iCloud."
        case .invalidPath(let path):
            return "Invalid file path “\(path)”."
        }
    }
}

protocol FileStoreProtocol: Sendable {
    var documentsURL: URL { get }
    var artworkDirectoryURL: URL { get }
    var incomingDirectoryURL: URL? { get }

    func listFilesInDocuments() throws -> [String]
    func listIncomingFiles() throws -> [URL]
    func fingerprint(for url: URL) async throws -> String
    func copyIntoDocuments(
        from sourceURL: URL,
        preferredFilename: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> String
    func moveIncomingToDocuments(from incomingURL: URL) async throws -> String
    func deleteIncomingFile(at incomingURL: URL) throws
    func deleteFile(atRelativePath relativePath: String) throws
    func fileExists(atRelativePath relativePath: String) -> Bool
    func saveArtwork(_ data: Data, filename: String) throws -> String
    func deleteArtwork(filename: String) throws
    func artworkURL(for filename: String) -> URL
    func mediaURL(forRelativePath relativePath: String) -> URL
}
