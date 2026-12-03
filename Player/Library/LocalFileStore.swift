import CryptoKit
import Foundation
import Synchronization

final class LocalFileStore: FileStoreProtocol, Sendable {
    let documentsURL: URL
    let artworkDirectoryURL: URL
    let incomingDirectoryURL: URL?

    private let ioQueue = DispatchQueue(label: "com.kevintram.player.filestore.io", qos: .userInitiated, attributes: .concurrent)
    private let reservationMutex = Mutex<Void>(())

    private static let fingerprintWindowBytes = 64 * 1024
    private static let copyChunkBytes = 256 * 1024

    init(
        documentsURL: URL,
        artworkDirectoryURL: URL,
        incomingDirectoryURL: URL?
    ) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: documentsURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: artworkDirectoryURL, withIntermediateDirectories: true)
        if let incomingDirectoryURL {
            try? fm.createDirectory(at: incomingDirectoryURL, withIntermediateDirectories: true)
        }

        self.documentsURL = documentsURL.resolvingSymlinksInPath().standardizedFileURL
        self.artworkDirectoryURL = artworkDirectoryURL.resolvingSymlinksInPath().standardizedFileURL
        self.incomingDirectoryURL = incomingDirectoryURL?.resolvingSymlinksInPath().standardizedFileURL
    }

    static func live(appGroupIdentifier: String = AppGroup.identifier) throws -> LocalFileStore {
        let fm = FileManager.default
        let documentsURL = try fm.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let appSupportURL = try fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let artworkURL = appSupportURL.appendingPathComponent("Artwork", isDirectory: true)
        let incomingURL = AppGroup.incomingDirectoryURL(identifier: appGroupIdentifier, fileManager: fm)

        return try LocalFileStore(
            documentsURL: documentsURL,
            artworkDirectoryURL: artworkURL,
            incomingDirectoryURL: incomingURL
        )
    }

    func listFilesInDocuments() throws -> [String] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: documentsURL.path) else { return [] }

        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isHiddenKey, .isSymbolicLinkKey]
        let keySet = Set(keys)
        guard let enumerator = fm.enumerator(
            at: documentsURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        // Resolve canonical root prefix once (preserves `/private/var` on iOS/macOS to match FileManager.enumerator).
        let canonicalBase = (try? documentsURL.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath) ?? documentsURL.path
        let canonicalPrefix = canonicalBase.hasSuffix("/") ? canonicalBase : canonicalBase + "/"
        let fallbackBase = documentsURL.path
        let fallbackPrefix = fallbackBase.hasSuffix("/") ? fallbackBase : fallbackBase + "/"
        var results: [String] = []

        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: keySet)
            if values?.isSymbolicLink == true {
                continue
            }

            let path = fileURL.path
            let relative: String
            if path.hasPrefix(canonicalPrefix) {
                relative = String(path.dropFirst(canonicalPrefix.count))
            } else if path.hasPrefix(fallbackPrefix) {
                relative = String(path.dropFirst(fallbackPrefix.count))
            } else {
                let resolved = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
                if resolved.hasPrefix(canonicalPrefix) {
                    relative = String(resolved.dropFirst(canonicalPrefix.count))
                } else if resolved.hasPrefix(fallbackPrefix) {
                    relative = String(resolved.dropFirst(fallbackPrefix.count))
                } else {
                    continue
                }
            }

            // Skip iOS's Documents/Inbox directory used for Open-In handoffs so LibrarySync never races or resurrects deleted items.
            if relative == "Inbox" || relative.hasPrefix("Inbox/") {
                if values?.isDirectory == true {
                    enumerator.skipDescendants()
                }
                continue
            }

            guard values?.isRegularFile == true, values?.isHidden != true else { continue }
            results.append(relative)
        }

        return results.sorted()
    }

    func listIncomingFiles() throws -> [URL] {
        guard let incomingDirectoryURL else { return [] }
        let fm = FileManager.default
        guard fm.fileExists(atPath: incomingDirectoryURL.path) else { return [] }

        let urls = try fm.contentsOfDirectory(
            at: incomingDirectoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isHiddenKey],
            options: [.skipsHiddenFiles]
        )
        return urls
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func fingerprint(for url: URL) async throws -> String {
        try await runOnIOQueue {
            try self.computeFingerprintSync(for: url)
        }
    }

    func copyIntoDocuments(
        from sourceURL: URL,
        preferredFilename: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> String {
        let sanitized = Self.sanitizeFilename(preferredFilename)
        return try await runOnIOQueue {
            try self.copyIntoDocumentsSync(
                from: sourceURL,
                sanitizedFilename: sanitized,
                onProgress: onProgress
            )
        }
    }

    func moveIncomingToDocuments(from incomingURL: URL) async throws -> String {
        let sanitized = Self.sanitizeFilename(incomingURL.lastPathComponent)
        return try await runOnIOQueue {
            try self.moveIncomingToDocumentsSync(from: incomingURL, sanitizedFilename: sanitized)
        }
    }

    func deleteIncomingFile(at incomingURL: URL) throws {
        guard let incomingDirectoryURL else { return }
        let candidate = incomingURL.resolvingSymlinksInPath().standardizedFileURL
        let basePath = incomingDirectoryURL.path
        let prefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
        guard candidate.path.hasPrefix(prefix) else {
            throw FileStoreError.invalidPath(incomingURL.path)
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: candidate.path) {
            try fm.removeItem(at: candidate)
        }
    }

    func deleteFile(atRelativePath relativePath: String) throws {
        let url = try validatedURL(forRelativePath: relativePath, under: documentsURL)
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }
    }

    func fileExists(atRelativePath relativePath: String) -> Bool {
        guard let url = try? validatedURL(forRelativePath: relativePath, under: documentsURL) else {
            return false
        }
        return FileManager.default.fileExists(atPath: url.path)
    }

    func saveArtwork(_ data: Data, filename: String) throws -> String {
        let sanitized = Self.sanitizeFilename(filename)
        let destination = try validatedURL(forRelativePath: sanitized, under: artworkDirectoryURL)
        let fm = FileManager.default
        try fm.createDirectory(at: artworkDirectoryURL, withIntermediateDirectories: true)
        try data.write(to: destination, options: .atomic)
        return sanitized
    }

    func deleteArtwork(filename: String) throws {
        let url = try validatedURL(forRelativePath: filename, under: artworkDirectoryURL)
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }
    }

    func artworkURL(for filename: String) -> URL {
        artworkDirectoryURL.appendingPathComponent(Self.sanitizeFilename(filename))
    }

    func mediaURL(forRelativePath relativePath: String) -> URL {
        documentsURL.appendingPathComponent(relativePath)
    }

    // MARK: - Private I/O Helpers

    private func runOnIOQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                do {
                    try Task.checkCancellation()
                    let value = try work()
                    continuation.resume(returning: value)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func computeFingerprintSync(for url: URL) throws -> String {
        let filename = url.lastPathComponent
        let needsAccess = url.startAccessingSecurityScopedResource()
        defer {
            if needsAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        var coordinatorError: NSError?
        var result: Result<String, Error>?

        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinatorError) { coordinatedURL in
            result = Result {
                try self.hashFile(at: coordinatedURL)
            }
        }

        if let coordinatorError {
            throw classifyError(coordinatorError, filename: filename)
        }

        switch result {
        case .success(let fingerprint):
            return fingerprint
        case .failure(let error):
            throw classifyError(error, filename: filename)
        case .none:
            throw FileStoreError.unreadableFile(filename)
        }
    }

    private func hashFile(at url: URL) throws -> String {
        let resolved = url.resolvingSymlinksInPath()
        let handle = try FileHandle(forReadingFrom: resolved)
        defer { try? handle.close() }

        let fileSize = try handle.seekToEnd()
        try handle.seek(toOffset: 0)

        var hasher = SHA256()
        var sizeLE = fileSize.littleEndian
        withUnsafeBytes(of: &sizeLE) { hasher.update(bufferPointer: $0) }

        let headData = try readExact(from: handle, count: Self.fingerprintWindowBytes)
        if !headData.isEmpty {
            hasher.update(data: headData)
        }

        if fileSize > UInt64(Self.fingerprintWindowBytes) {
            let tailOffset = fileSize - UInt64(Self.fingerprintWindowBytes)
            try handle.seek(toOffset: tailOffset)
            let tailData = try readExact(from: handle, count: Self.fingerprintWindowBytes)
            if !tailData.isEmpty {
                hasher.update(data: tailData)
            }
        }

        let digest = hasher.finalize()
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "\(fileSize)-\(hex)"
    }

    private func readExact(from handle: FileHandle, count: Int) throws -> Data {
        var buffer = Data()
        buffer.reserveCapacity(count)
        while buffer.count < count {
            guard let chunk = try handle.read(upToCount: count - buffer.count), !chunk.isEmpty else {
                break
            }
            buffer.append(chunk)
        }
        return buffer
    }

    private func copyIntoDocumentsSync(
        from sourceURL: URL,
        sanitizedFilename: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) throws -> String {
        let needsAccess = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if needsAccess {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        var coordinatorError: NSError?
        var copyResult: Result<String, Error>?

        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: sourceURL, options: [], error: &coordinatorError) { coordinatedURL in
            copyResult = Result {
                try self.stagedStreamCopy(
                    from: coordinatedURL,
                    sanitizedFilename: sanitizedFilename,
                    onProgress: onProgress
                )
            }
        }

        if let coordinatorError {
            throw classifyError(coordinatorError, filename: sanitizedFilename)
        }

        switch copyResult {
        case .success(let relativePath):
            return relativePath
        case .failure(let error):
            throw classifyError(error, filename: sanitizedFilename)
        case .none:
            throw FileStoreError.unreadableFile(sanitizedFilename)
        }
    }

    private func stagedStreamCopy(
        from sourceURL: URL,
        sanitizedFilename: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) throws -> String {
        let fm = FileManager.default
        let resolvedSource = sourceURL.resolvingSymlinksInPath()
        let reader = try FileHandle(forReadingFrom: resolvedSource)
        defer { try? reader.close() }

        let totalBytes = Int64(try reader.seekToEnd())
        try reader.seek(toOffset: 0)

        if let freeSpace = availableCapacityBytes(), totalBytes > 0, freeSpace < totalBytes {
            throw FileStoreError.notEnoughStorage
        }

        // Copy to a staging file outside Documents/ so LibrarySync never sees a half-written file.
        let stagingURL = fm.temporaryDirectory.appendingPathComponent("player-import-\(UUID().uuidString)")
        guard fm.createFile(atPath: stagingURL.path, contents: nil) else {
            throw FileStoreError.unreadableFile(sanitizedFilename)
        }

        var movedToDocuments = false
        defer {
            if !movedToDocuments {
                try? fm.removeItem(at: stagingURL)
            }
        }

        let writer = try FileHandle(forWritingTo: stagingURL)
        do {
            var copiedBytes: Int64 = 0
            onProgress(0)

            while true {
                guard let chunk = try reader.read(upToCount: Self.copyChunkBytes), !chunk.isEmpty else {
                    break
                }
                try writer.write(contentsOf: chunk)
                copiedBytes += Int64(chunk.count)
                if totalBytes > 0 {
                    onProgress(min(Double(copiedBytes) / Double(totalBytes), 0.99))
                }
            }
            try writer.close()
        } catch {
            try? writer.close()
            throw error
        }

        let finalFilename = try moveAtomicallyIntoDocuments(from: stagingURL, preferredFilename: sanitizedFilename)
        movedToDocuments = true
        onProgress(1.0)
        return finalFilename
    }

    private func moveIncomingToDocumentsSync(from incomingURL: URL, sanitizedFilename: String) throws -> String {
        do {
            return try moveAtomicallyIntoDocuments(from: incomingURL, preferredFilename: sanitizedFilename)
        } catch {
            throw classifyError(error, filename: sanitizedFilename)
        }
    }

    private func moveAtomicallyIntoDocuments(from sourceURL: URL, preferredFilename: String) throws -> String {
        try reservationMutex.withLock { _ in
            let fm = FileManager.default
            let baseURL = documentsURL.appendingPathComponent(preferredFilename)
            let stem = baseURL.deletingPathExtension().lastPathComponent
            let ext = baseURL.pathExtension

            var attempt = 1
            while true {
                let candidateName: String
                if attempt == 1 {
                    candidateName = preferredFilename
                } else {
                    candidateName = ext.isEmpty ? "\(stem) \(attempt)" : "\(stem) \(attempt).\(ext)"
                }
                let destinationURL = documentsURL.appendingPathComponent(candidateName)

                do {
                    try fm.moveItem(at: sourceURL, to: destinationURL)
                    return candidateName
                } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
                    attempt += 1
                    continue
                } catch let error as NSError where isCrossDeviceError(error) {
                    try fm.copyItem(at: sourceURL, to: destinationURL)
                    try fm.removeItem(at: sourceURL)
                    return candidateName
                }
            }
        }
    }

    private func validatedURL(forRelativePath relativePath: String, under baseDirectory: URL) throws -> URL {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else {
            throw FileStoreError.invalidPath(relativePath)
        }

        let candidate = baseDirectory.appendingPathComponent(trimmed).standardizedFileURL
        let basePath = baseDirectory.standardizedFileURL.path
        let prefix = basePath.hasSuffix("/") ? basePath : basePath + "/"

        guard candidate.path.hasPrefix(prefix) else {
            throw FileStoreError.invalidPath(relativePath)
        }
        return candidate
    }

    static func sanitizeFilename(_ raw: String) -> String {
        // Take last path component, strip leading dots so files are never hidden from LibrarySync.
        let lastComponent = (raw as NSString).lastPathComponent
        let replaced = lastComponent
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let strippedDots = String(replaced.drop(while: { $0 == "." }))
        if strippedDots.isEmpty || strippedDots == "." || strippedDots == ".." {
            return UUID().uuidString
        }
        return strippedDots
    }

    private func availableCapacityBytes() -> Int64? {
        let values = try? documentsURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    private func isCrossDeviceError(_ error: NSError) -> Bool {
        if error.domain == NSPOSIXErrorDomain && error.code == Int(EXDEV) {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isCrossDeviceError(underlying)
        }
        return false
    }

    private func classifyError(_ error: Error, filename: String) -> Error {
        if error is FileStoreError || error is CancellationError {
            return error
        }

        var current: NSError? = error as NSError
        while let nsError = current {
            if nsError.domain == NSCocoaErrorDomain {
                switch nsError.code {
                case NSFileWriteOutOfSpaceError:
                    return FileStoreError.notEnoughStorage
                case NSUbiquitousFileUnavailableError,
                     NSUbiquitousFileNotUploadedDueToQuotaError,
                     NSUbiquitousFileUbiquityServerNotAvailable:
                    return FileStoreError.iCloudDownloadFailed(filename)
                default:
                    break
                }
            } else if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOSPC) {
                return FileStoreError.notEnoughStorage
            } else if nsError.domain == NSURLErrorDomain {
                return FileStoreError.iCloudDownloadFailed(filename)
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        }

        return FileStoreError.unreadableFile(filename)
    }
}
