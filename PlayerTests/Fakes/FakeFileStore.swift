import Foundation
import Synchronization
@testable import Player

final class FakeFileStore: FileStoreProtocol, Sendable {
    let documentsURL: URL
    let artworkDirectoryURL: URL
    let incomingDirectoryURL: URL?

    private struct State {
        var documentFiles: [String: String] = [:] // relativePath -> fingerprint
        var sourceFingerprints: [String: String] = [:] // sourceURL.path -> fingerprint
        var incomingFiles: [URL: String] = [:] // incomingURL -> fingerprint
        var artworkFiles: [String: Data] = [:]
        var copyFailuresByFilename: [String: Error] = [:]
        var listDocumentsError: Error?
    }

    private let state = Mutex(State())

    func setListDocumentsError(_ error: Error?) {
        state.withLock { $0.listDocumentsError = error }
    }

    init(
        documentsURL: URL = URL(fileURLWithPath: "/fake/Documents", isDirectory: true),
        artworkDirectoryURL: URL = URL(fileURLWithPath: "/fake/AppSupport/Artwork", isDirectory: true),
        incomingDirectoryURL: URL? = URL(fileURLWithPath: "/fake/AppGroup/Incoming", isDirectory: true)
    ) {
        self.documentsURL = documentsURL
        self.artworkDirectoryURL = artworkDirectoryURL
        self.incomingDirectoryURL = incomingDirectoryURL
    }

    func seedDocumentFile(relativePath: String, fingerprint: String) {
        state.withLock { $0.documentFiles[relativePath] = fingerprint }
    }

    func removeDocumentFile(relativePath: String) {
        state.withLock { _ = $0.documentFiles.removeValue(forKey: relativePath) }
    }

    func seedSourceFile(url: URL, fingerprint: String) {
        state.withLock { $0.sourceFingerprints[url.path] = fingerprint }
    }

    func seedIncomingFile(url: URL, fingerprint: String) {
        state.withLock {
            $0.incomingFiles[url] = fingerprint
            $0.sourceFingerprints[url.path] = fingerprint
        }
    }

    func setCopyFailure(_ error: Error, forFilename filename: String) {
        state.withLock { $0.copyFailuresByFilename[filename] = error }
    }

    func savedArtworkData(for filename: String) -> Data? {
        state.withLock { $0.artworkFiles[filename] }
    }

    func listFilesInDocuments() throws -> [String] {
        try state.withLock { s in
            if let error = s.listDocumentsError {
                throw error
            }
            return s.documentFiles.keys.sorted()
        }
    }

    func listIncomingFiles() throws -> [URL] {
        state.withLock { Array($0.incomingFiles.keys).sorted { $0.lastPathComponent < $1.lastPathComponent } }
    }

    func fingerprint(for url: URL) async throws -> String {
        try state.withLock { s in
            if let fp = s.sourceFingerprints[url.path] {
                return fp
            }
            let docsPrefix = documentsURL.path.hasSuffix("/") ? documentsURL.path : documentsURL.path + "/"
            if url.path.hasPrefix(docsPrefix) {
                let relative = String(url.path.dropFirst(docsPrefix.count))
                if let fp = s.documentFiles[relative] {
                    return fp
                }
            }
            throw FileStoreError.unreadableFile(url.lastPathComponent)
        }
    }

    func copyIntoDocuments(
        from sourceURL: URL,
        preferredFilename: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> String {
        let relativePath: String = try state.withLock { s in
            if let errorToThrow = s.copyFailuresByFilename[preferredFilename] {
                throw errorToThrow
            }
            guard let fp = s.sourceFingerprints[sourceURL.path] else {
                throw FileStoreError.unreadableFile(preferredFilename)
            }
            let dest = Self.uniqueName(preferredFilename, existing: s.documentFiles)
            s.documentFiles[dest] = fp
            return dest
        }
        onProgress(0.5)
        onProgress(1.0)
        return relativePath
    }

    func moveIncomingToDocuments(from incomingURL: URL) async throws -> String {
        try state.withLock { s in
            guard let fp = s.incomingFiles.removeValue(forKey: incomingURL) else {
                throw FileStoreError.unreadableFile(incomingURL.lastPathComponent)
            }
            let dest = Self.uniqueName(incomingURL.lastPathComponent, existing: s.documentFiles)
            s.documentFiles[dest] = fp
            return dest
        }
    }

    func deleteIncomingFile(at incomingURL: URL) throws {
        state.withLock { _ = $0.incomingFiles.removeValue(forKey: incomingURL) }
    }

    func deleteFile(atRelativePath relativePath: String) throws {
        state.withLock { _ = $0.documentFiles.removeValue(forKey: relativePath) }
    }

    func fileExists(atRelativePath relativePath: String) -> Bool {
        state.withLock { $0.documentFiles[relativePath] != nil }
    }

    func saveArtwork(_ data: Data, filename: String) throws -> String {
        state.withLock { $0.artworkFiles[filename] = data }
        return filename
    }

    func deleteArtwork(filename: String) throws {
        state.withLock { _ = $0.artworkFiles.removeValue(forKey: filename) }
    }

    func artworkURL(for filename: String) -> URL {
        artworkDirectoryURL.appendingPathComponent(filename)
    }

    func mediaURL(forRelativePath relativePath: String) -> URL {
        documentsURL.appendingPathComponent(relativePath)
    }

    private static func uniqueName(_ preferred: String, existing: [String: String]) -> String {
        if existing[preferred] == nil {
            return preferred
        }
        let url = URL(fileURLWithPath: preferred)
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var index = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
            if existing[candidate] == nil {
                return candidate
            }
            index += 1
        }
    }
}
