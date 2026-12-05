import CryptoKit
import Darwin
import Foundation
import Synchronization

final class LocalFileStore: FileStoreProtocol, Sendable {
    let documentsURL: URL
    let artworkDirectoryURL: URL
    let incomingDirectoryURL: URL?

    private let ioQueue = DispatchQueue(label: "com.kevintram.player.filestore.io", qos: .userInitiated, attributes: .concurrent)
    private let reservationMutex = Mutex<Void>(())

    private static let fingerprintWindowBytes = 64 * 1024
    private static let copyChunkBytes = 2 * 1024 * 1024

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
        try await runOnIOQueue { isCancelled, registerCoordinator in
            try self.computeFingerprintSync(
                for: url,
                isCancelled: isCancelled,
                registerCoordinator: registerCoordinator
            )
        }
    }

    func copyIntoDocuments(
        from sourceURL: URL,
        preferredFilename: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> String {
        let sanitized = Self.sanitizeFilename(preferredFilename)
        return try await runOnIOQueue { isCancelled, registerCoordinator in
            try self.copyIntoDocumentsSync(
                from: sourceURL,
                sanitizedFilename: sanitized,
                isCancelled: isCancelled,
                registerCoordinator: registerCoordinator,
                onProgress: onProgress
            )
        }
    }

    func importFileIntoDocuments(
        from sourceURL: URL,
        preferredFilename: String,
        moveIfPossible: Bool,
        shouldImport: @escaping @Sendable (String) async -> Bool,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> FileImportDisposition {
        let sanitized = Self.sanitizeFilename(preferredFilename)
        if moveIfPossible {
            let fingerprint = try await runOnIOQueue { isCancelled, _ in
                if isCancelled() { throw CancellationError() }
                do {
                    return try self.hashFile(at: sourceURL)
                } catch {
                    throw self.classifyError(error, filename: sanitized)
                }
            }
            try Task.checkCancellation()
            guard await shouldImport(fingerprint) else {
                return .duplicate(fingerprint: fingerprint)
            }
            try Task.checkCancellation()
            let relativePath = try await runOnIOQueue { isCancelled, _ in
                if isCancelled() { throw CancellationError() }
                do {
                    return try self.moveAtomicallyIntoDocuments(
                        from: sourceURL,
                        preferredFilename: sanitized,
                        isCancelled: isCancelled
                    )
                } catch {
                    throw self.classifyError(error, filename: sanitized)
                }
            }
            onProgress(1.0)
            return .imported(relativePath: relativePath, fingerprint: fingerprint)
        }

        // 1. Hash under a short coordinated read first so duplicates never waste disk I/O or fail on storage space.
        let fingerprint = try await runOnIOQueue { isCancelled, registerCoordinator in
            try self.coordinateReading(
                at: sourceURL,
                filename: sanitized,
                isCancelled: isCancelled,
                registerCoordinator: registerCoordinator
            ) { coordinatedURL in
                try self.hashFile(at: coordinatedURL)
            }
        }
        try Task.checkCancellation()

        // 2. Check dedupe purely in async Swift (no DispatchSemaphore, full structured cancellation).
        guard await shouldImport(fingerprint) else {
            return .duplicate(fingerprint: fingerprint)
        }
        try Task.checkCancellation()

        // 3. Stage/clone and atomically move into Documents/.
        let relativePath = try await runOnIOQueue { isCancelled, registerCoordinator in
            try self.copyIntoDocumentsSync(
                from: sourceURL,
                sanitizedFilename: sanitized,
                isCancelled: isCancelled,
                registerCoordinator: registerCoordinator,
                onProgress: onProgress
            )
        }
        return .imported(relativePath: relativePath, fingerprint: fingerprint)
    }

    func moveIncomingToDocuments(from incomingURL: URL) async throws -> String {
        let sanitized = Self.sanitizeFilename(incomingURL.lastPathComponent)
        return try await runOnIOQueue { isCancelled, _ in
            try self.moveIncomingToDocumentsSync(
                from: incomingURL,
                sanitizedFilename: sanitized,
                isCancelled: isCancelled
            )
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

    /// Removes orphaned hidden staging files left behind by a crashed import or Share Extension run.
    func cleanStaleStagingFiles(olderThan cutoff: Date = Date()) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.creationDateKey, .contentModificationDateKey]
        let keySet = Set(keys)

        func sweep(directory: URL, prefix: String) {
            guard let entries = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else {
                return
            }
            for url in entries where url.lastPathComponent.hasPrefix(prefix) {
                let values = try? url.resourceValues(forKeys: keySet)
                let timestamp = values?.contentModificationDate ?? values?.creationDate
                if let timestamp, timestamp >= cutoff {
                    continue
                }
                try? fm.removeItem(at: url)
            }
        }

        sweep(directory: documentsURL, prefix: ".player-import-")
        sweep(directory: fm.temporaryDirectory, prefix: "player-import-")
        if let incomingDirectoryURL {
            sweep(directory: incomingDirectoryURL, prefix: ".staging-")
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

    /// Wraps `NSFileCoordinator` for cross-thread `.cancel()` invocation (documented thread-safe by Foundation).
    private final class CoordinatorCancelBox: @unchecked Sendable {
        let coordinator: NSFileCoordinator
        init(_ coordinator: NSFileCoordinator) {
            self.coordinator = coordinator
        }
        func cancel() {
            coordinator.cancel()
        }
    }

    private struct IOState {
        var cancelled = false
        var activeCoordinator: CoordinatorCancelBox?
    }

    private func runOnIOQueue<T: Sendable>(
        _ work: @escaping @Sendable (
            _ isCancelled: @Sendable () -> Bool,
            _ registerCoordinator: @Sendable (CoordinatorCancelBox?) -> Void
        ) throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let state = Mutex(IOState())
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                ioQueue.async {
                    defer {
                        state.withLock { $0.activeCoordinator = nil }
                    }
                    do {
                        if state.withLock({ $0.cancelled }) {
                            throw CancellationError()
                        }
                        let value = try work(
                            { state.withLock { $0.cancelled } },
                            { box in
                                let shouldCancel = state.withLock { s -> Bool in
                                    s.activeCoordinator = box
                                    return s.cancelled
                                }
                                if shouldCancel {
                                    box?.cancel()
                                }
                            }
                        )
                        continuation.resume(returning: value)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            let box = state.withLock { s -> CoordinatorCancelBox? in
                s.cancelled = true
                return s.activeCoordinator
            }
            box?.cancel()
        }
    }

    private func coordinateReading<T>(
        at url: URL,
        filename: String,
        isCancelled: @Sendable () -> Bool,
        registerCoordinator: @Sendable (CoordinatorCancelBox?) -> Void,
        _ body: (URL) throws -> T
    ) throws -> T {
        let needsAccess = url.startAccessingSecurityScopedResource()
        defer {
            if needsAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        var coordinatorError: NSError?
        var result: Result<T, Error>?

        let coordinator = NSFileCoordinator(filePresenter: nil)
        registerCoordinator(CoordinatorCancelBox(coordinator))
        defer { registerCoordinator(nil) }
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinatorError) { coordinatedURL in
            result = Result {
                if isCancelled() { throw CancellationError() }
                return try body(coordinatedURL)
            }
        }

        if isCancelled() {
            throw CancellationError()
        }
        if let coordinatorError {
            throw classifyError(coordinatorError, filename: filename)
        }

        switch result {
        case .success(let value):
            return value
        case .failure(let error):
            throw classifyError(error, filename: filename)
        case .none:
            throw FileStoreError.unreadableFile(filename)
        }
    }

    private func computeFingerprintSync(
        for url: URL,
        isCancelled: @Sendable () -> Bool,
        registerCoordinator: @Sendable (CoordinatorCancelBox?) -> Void
    ) throws -> String {
        try coordinateReading(
            at: url,
            filename: url.lastPathComponent,
            isCancelled: isCancelled,
            registerCoordinator: registerCoordinator
        ) { coordinatedURL in
            try self.hashFile(at: coordinatedURL)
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
        isCancelled: @Sendable () -> Bool,
        registerCoordinator: @Sendable (CoordinatorCancelBox?) -> Void,
        onProgress: @escaping @Sendable (Double) -> Void
    ) throws -> String {
        try coordinateReading(
            at: sourceURL,
            filename: sanitizedFilename,
            isCancelled: isCancelled,
            registerCoordinator: registerCoordinator
        ) { coordinatedURL in
            let stagingURL = try self.stageCloneOrStreamCopy(
                from: coordinatedURL,
                sanitizedFilename: sanitizedFilename,
                isCancelled: isCancelled,
                onProgress: onProgress
            )
            var moved = false
            defer {
                if !moved {
                    try? FileManager.default.removeItem(at: stagingURL)
                }
            }
            let finalFilename = try self.moveAtomicallyIntoDocuments(
                from: stagingURL,
                preferredFilename: sanitizedFilename,
                isCancelled: isCancelled
            )
            moved = true
            onProgress(1.0)
            return finalFilename
        }
    }

    private func stageCloneOrStreamCopy(
        from sourceURL: URL,
        sanitizedFilename: String,
        isCancelled: @Sendable () -> Bool,
        onProgress: @escaping @Sendable (Double) -> Void
    ) throws -> URL {
        if isCancelled() { throw CancellationError() }
        let fm = FileManager.default
        let resolvedSource = sourceURL.resolvingSymlinksInPath()

        let resourceValues = try? resolvedSource.resourceValues(forKeys: [.isRegularFileKey])
        guard resourceValues?.isRegularFile == true else {
            throw FileStoreError.unreadableFile(sanitizedFilename)
        }

        // Fast path: O(1) APFS copy-on-write clone into a hidden file directly inside Documents/
        // (same volume guarantees atomic rename; LibrarySync skips hidden files).
        // Falls back cleanly to 2 MB chunked streaming copy on cross-volume/non-APFS/sandboxed sources.
        let cloneStagingURL = documentsURL.appendingPathComponent(".player-import-\(UUID().uuidString)")
        let cloned: Bool = resolvedSource.withUnsafeFileSystemRepresentation { srcPtr in
            guard let srcPtr else { return false }
            return cloneStagingURL.withUnsafeFileSystemRepresentation { dstPtr in
                guard let dstPtr else { return false }
                return Darwin.clonefile(srcPtr, dstPtr, UInt32(CLONE_NOOWNERCOPY)) == 0
            }
        }
        if cloned {
            if isCancelled() {
                try? fm.removeItem(at: cloneStagingURL)
                throw CancellationError()
            }
            normalizeClonedFileAttributes(at: cloneStagingURL)
            return cloneStagingURL
        }

        return try stageStreamCopy(
            from: resolvedSource,
            sanitizedFilename: sanitizedFilename,
            isCancelled: isCancelled,
            onProgress: onProgress
        )
    }

    private func normalizeClonedFileAttributes(at url: URL) {
        // Clear inherited immutable/append flags, normalize read-only permissions, drop quarantine xattr,
        // and apply standard background-playable data protection so locked playback & deletion always succeed.
        url.withUnsafeFileSystemRepresentation { ptr in
            guard let ptr else { return }
            _ = chflags(ptr, 0)
            _ = chmod(ptr, 0o644)
            _ = removexattr(ptr, "com.apple.quarantine", 0)
        }
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
    }

    internal func stagedStreamCopy(
        from sourceURL: URL,
        sanitizedFilename: String,
        isCancelled: @Sendable () -> Bool,
        onProgress: @escaping @Sendable (Double) -> Void
    ) throws -> String {
        let stagingURL = try stageStreamCopy(
            from: sourceURL,
            sanitizedFilename: sanitizedFilename,
            isCancelled: isCancelled,
            onProgress: onProgress
        )
        var moved = false
        defer {
            if !moved {
                try? FileManager.default.removeItem(at: stagingURL)
            }
        }
        if isCancelled() { throw CancellationError() }
        let finalFilename = try moveAtomicallyIntoDocuments(
            from: stagingURL,
            preferredFilename: sanitizedFilename,
            isCancelled: isCancelled
        )
        moved = true
        onProgress(1.0)
        return finalFilename
    }

    private func stageStreamCopy(
        from sourceURL: URL,
        sanitizedFilename: String,
        isCancelled: @Sendable () -> Bool,
        onProgress: @escaping @Sendable (Double) -> Void
    ) throws -> URL {
        let fm = FileManager.default
        let resolvedSource = sourceURL.resolvingSymlinksInPath()
        let reader = try FileHandle(forReadingFrom: resolvedSource)
        defer { try? reader.close() }

        let totalBytes = Int64(try reader.seekToEnd())
        try reader.seek(toOffset: 0)

        if let freeSpace = availableCapacityBytes(), totalBytes > 0, freeSpace < totalBytes {
            throw FileStoreError.notEnoughStorage
        }

        // Write to a hidden staging file inside Documents/ so LibrarySync (.skipsHiddenFiles) never sees
        // a half-written file and the final rename into place is always same-volume atomic.
        let stagingURL = documentsURL.appendingPathComponent(".player-import-\(UUID().uuidString)")
        guard fm.createFile(
            atPath: stagingURL.path,
            contents: nil,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        ) else {
            throw FileStoreError.unreadableFile(sanitizedFilename)
        }

        var completed = false
        defer {
            if !completed {
                try? fm.removeItem(at: stagingURL)
            }
        }

        let writer = try FileHandle(forWritingTo: stagingURL)
        do {
            var copiedBytes: Int64 = 0
            onProgress(0)

            var done = false
            while !done {
                try autoreleasepool {
                    if isCancelled() { throw CancellationError() }
                    guard let chunk = try reader.read(upToCount: Self.copyChunkBytes), !chunk.isEmpty else {
                        done = true
                        return
                    }
                    try writer.write(contentsOf: chunk)
                    copiedBytes += Int64(chunk.count)
                    if totalBytes > 0 {
                        onProgress(min(Double(copiedBytes) / Double(totalBytes), 0.99))
                    }
                }
            }
            try writer.close()
        } catch {
            try? writer.close()
            throw error
        }

        if isCancelled() { throw CancellationError() }
        completed = true
        return stagingURL
    }

    private func moveIncomingToDocumentsSync(
        from incomingURL: URL,
        sanitizedFilename: String,
        isCancelled: @Sendable () -> Bool
    ) throws -> String {
        do {
            return try moveAtomicallyIntoDocuments(
                from: incomingURL,
                preferredFilename: sanitizedFilename,
                isCancelled: isCancelled
            )
        } catch {
            throw classifyError(error, filename: sanitizedFilename)
        }
    }

    private func moveAtomicallyIntoDocuments(
        from sourceURL: URL,
        preferredFilename: String,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> String {
        let firstTry: UniqueMoveOutcome = try reservationMutex.withLock { _ in
            try FileStagingSupport.moveToUniqueDestination(
                from: sourceURL,
                in: documentsURL,
                preferredFilename: preferredFilename
            )
        }

        switch firstTry {
        case .moved(let filename):
            return filename
        case .crossDevice:
            // Copy outside reservationMutex into a hidden staging file inside Documents/ first
            // so visible Documents/ never exposes a half-written file and collision retries stay atomic.
            if isCancelled() { throw CancellationError() }
            let fm = FileManager.default
            let stagingURL = documentsURL.appendingPathComponent(".player-import-\(UUID().uuidString)")
            var movedStaging = false
            defer {
                if !movedStaging {
                    try? fm.removeItem(at: stagingURL)
                }
            }
            try fm.copyItem(at: sourceURL, to: stagingURL)
            if isCancelled() { throw CancellationError() }
            normalizeClonedFileAttributes(at: stagingURL)

            let finalName: String = try reservationMutex.withLock { _ in
                switch try FileStagingSupport.moveToUniqueDestination(
                    from: stagingURL,
                    in: documentsURL,
                    preferredFilename: preferredFilename,
                    fileManager: fm
                ) {
                case .moved(let name):
                    return name
                case .crossDevice:
                    throw FileStoreError.unreadableFile(preferredFilename)
                }
            }
            movedStaging = true
            try? fm.removeItem(at: sourceURL)
            return finalName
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
        FileStagingSupport.sanitizeFilename(raw)
    }

    private func availableCapacityBytes() -> Int64? {
        let values = try? documentsURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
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
