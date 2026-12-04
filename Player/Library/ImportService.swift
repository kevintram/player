import Foundation
import SwiftData
import Synchronization

enum ImportFailureReason: Equatable, Sendable {
    case unsupportedFormat(String)
    case unreadableFile
    case notEnoughStorage
    case iCloudDownloadFailed

    var userMessage: String {
        switch self {
        case .unsupportedFormat(let ext):
            if ext.isEmpty {
                return "This file format isn’t supported."
            }
            return "\(ext) files aren’t supported."
        case .unreadableFile:
            return "The file couldn’t be read."
        case .notEnoughStorage:
            return "There isn’t enough storage space."
        case .iCloudDownloadFailed:
            return "Couldn’t download the file from iCloud."
        }
    }

    static func from(_ error: Error) -> ImportFailureReason {
        if let fileError = error as? FileStoreError {
            switch fileError {
            case .notEnoughStorage:
                return .notEnoughStorage
            case .iCloudDownloadFailed:
                return .iCloudDownloadFailed
            case .unreadableFile, .invalidPath:
                return .unreadableFile
            }
        }

        var current: NSError? = error as NSError
        while let nsError = current {
            if nsError.domain == NSCocoaErrorDomain {
                switch nsError.code {
                case NSFileWriteOutOfSpaceError:
                    return .notEnoughStorage
                case NSUbiquitousFileUnavailableError,
                     NSUbiquitousFileNotUploadedDueToQuotaError,
                     NSUbiquitousFileUbiquityServerNotAvailable:
                    return .iCloudDownloadFailed
                default:
                    break
                }
            } else if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOSPC) {
                return .notEnoughStorage
            } else if nsError.domain == NSURLErrorDomain || nsError.domain == "PHPhotosErrorDomain" {
                return .iCloudDownloadFailed
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return .unreadableFile
    }
}

struct ImportFailure: Error, Equatable, Sendable {
    let filename: String
    let reason: ImportFailureReason
}

struct ImportBatchResult: Equatable, Sendable {
    let importedIDs: [UUID]
    let skippedDuplicates: Int
    let failures: [ImportFailure]
}

struct ActiveImportSnapshot: Sendable {
    let itemIDs: Set<UUID>
    let relativePaths: Set<String>
    let fingerprints: Set<String>
}

struct DeferredImportSource: Sendable {
    let suggestedFilename: String
    let format: SupportedMediaFormat
    let fallbackTitle: String
    /// Exports/stages a caller-owned local file URL. ImportService atomically moves it into `Documents/`
    /// or deletes it on duplicate, failure, or cancellation.
    let prepareFile: @Sendable (_ onProgress: @escaping @Sendable (Double) -> Void) async throws -> URL
}

actor ImportService {
    static let defaultMaxConcurrentImports = 3

    private let fileStore: any FileStoreProtocol
    private let mediaInspector: any MediaInspectorProtocol
    private let clock: any ClockProtocol
    private let dataActor: LibraryDataActor
    private let onLibraryChanged: @Sendable () -> Void
    private let onImportProgress: @Sendable (UUID, Double?) -> Void
    private let structuralNotifyInterval: Duration
    private let progressMinInterval: Duration
    private let maxConcurrentImports: Int

    private var activeItemIDs = Set<UUID>()
    private var inFlightRelativePaths = Set<String>()
    private var inFlightFingerprints = Set<String>()

    private var lastStructuralNotify: ContinuousClock.Instant?
    private var hasUnnotifiedStructuralChanges = false
    private var trailingNotifyTask: Task<Void, Never>?

    init(
        dataActor: LibraryDataActor,
        fileStore: any FileStoreProtocol,
        mediaInspector: any MediaInspectorProtocol,
        clock: any ClockProtocol,
        onLibraryChanged: @escaping @Sendable () -> Void = {},
        onImportProgress: @escaping @Sendable (UUID, Double?) -> Void = { _, _ in },
        structuralNotifyInterval: Duration = .milliseconds(150),
        progressMinInterval: Duration = .milliseconds(66),
        maxConcurrentImports: Int = ImportService.defaultMaxConcurrentImports
    ) {
        self.dataActor = dataActor
        self.fileStore = fileStore
        self.mediaInspector = mediaInspector
        self.clock = clock
        self.onLibraryChanged = onLibraryChanged
        self.onImportProgress = onImportProgress
        self.structuralNotifyInterval = structuralNotifyInterval
        self.progressMinInterval = progressMinInterval
        self.maxConcurrentImports = max(1, maxConcurrentImports)
    }

    init(
        modelContainer: ModelContainer,
        fileStore: any FileStoreProtocol,
        mediaInspector: any MediaInspectorProtocol,
        clock: any ClockProtocol,
        onLibraryChanged: @escaping @Sendable () -> Void = {},
        onImportProgress: @escaping @Sendable (UUID, Double?) -> Void = { _, _ in },
        structuralNotifyInterval: Duration = .milliseconds(150),
        progressMinInterval: Duration = .milliseconds(66),
        maxConcurrentImports: Int = ImportService.defaultMaxConcurrentImports
    ) {
        self.init(
            dataActor: LibraryDataActor(modelContainer: modelContainer),
            fileStore: fileStore,
            mediaInspector: mediaInspector,
            clock: clock,
            onLibraryChanged: onLibraryChanged,
            onImportProgress: onImportProgress,
            structuralNotifyInterval: structuralNotifyInterval,
            progressMinInterval: progressMinInterval,
            maxConcurrentImports: maxConcurrentImports
        )
    }

    private func notifyStructureImmediately() {
        trailingNotifyTask?.cancel()
        trailingNotifyTask = nil
        hasUnnotifiedStructuralChanges = false
        lastStructuralNotify = ContinuousClock.now
        onLibraryChanged()
    }

    private func notifyStructureThrottled() {
        let now = ContinuousClock.now
        if let last = lastStructuralNotify {
            let elapsed = last.duration(to: now)
            if elapsed >= structuralNotifyInterval {
                notifyStructureImmediately()
            } else {
                hasUnnotifiedStructuralChanges = true
                if trailingNotifyTask == nil {
                    let remaining = structuralNotifyInterval - elapsed
                    trailingNotifyTask = Task { [weak self] in
                        try? await Task.sleep(for: remaining)
                        guard !Task.isCancelled else { return }
                        await self?.flushStructuralNotification()
                    }
                }
            }
        } else {
            notifyStructureImmediately()
        }
    }

    private func flushStructuralNotification() {
        trailingNotifyTask?.cancel()
        trailingNotifyTask = nil
        guard hasUnnotifiedStructuralChanges else { return }
        hasUnnotifiedStructuralChanges = false
        lastStructuralNotify = ContinuousClock.now
        onLibraryChanged()
    }

    func activeSnapshot() -> ActiveImportSnapshot {
        ActiveImportSnapshot(
            itemIDs: activeItemIDs,
            relativePaths: inFlightRelativePaths,
            fingerprints: inFlightFingerprints
        )
    }

    private enum ImportPayload: Sendable {
        case direct(URL)
        case deferred(@Sendable (_ onProgress: @escaping @Sendable (Double) -> Void) async throws -> URL)
    }

    private struct QueuedItem: Sendable {
        let originalIndex: Int
        let id: UUID
        let filename: String
        let format: SupportedMediaFormat
        let fallbackTitle: String
        let payload: ImportPayload
    }

    private enum ItemOutcome: Sendable {
        case imported(UUID)
        case duplicate
        case failed(ImportFailure)
        case cancelled
    }

    func importFiles(urls: [URL]) async -> ImportBatchResult {
        guard !urls.isEmpty else {
            return ImportBatchResult(importedIDs: [], skippedDuplicates: 0, failures: [])
        }
        return await PerformanceSignposts.measureAsync(PerformanceSignposts.batchImport) {
            var initialFailures: [(Int, ImportFailure)] = []
            var queued: [QueuedItem] = []
            for (index, url) in urls.enumerated() {
                let filename = url.lastPathComponent
                guard let format = SupportedMediaFormat(url: url) else {
                    initialFailures.append((
                        index,
                        ImportFailure(
                            filename: filename,
                            reason: .unsupportedFormat(url.pathExtension.uppercased())
                        )
                    ))
                    continue
                }
                queued.append(
                    QueuedItem(
                        originalIndex: index,
                        id: UUID(),
                        filename: filename,
                        format: format,
                        fallbackTitle: Self.fallbackTitle(for: url),
                        payload: .direct(url)
                    )
                )
            }
            return await performBatchImport(
                queued: queued,
                totalCount: urls.count,
                initialFailures: initialFailures
            )
        }
    }

    func importDeferredSources(_ sources: [DeferredImportSource]) async -> ImportBatchResult {
        guard !sources.isEmpty else {
            return ImportBatchResult(importedIDs: [], skippedDuplicates: 0, failures: [])
        }
        return await PerformanceSignposts.measureAsync(PerformanceSignposts.batchImport) {
            let queued = sources.enumerated().map { index, source in
                QueuedItem(
                    originalIndex: index,
                    id: UUID(),
                    filename: source.suggestedFilename,
                    format: source.format,
                    fallbackTitle: source.fallbackTitle,
                    payload: .deferred(source.prepareFile)
                )
            }
            return await performBatchImport(
                queued: queued,
                totalCount: sources.count,
                initialFailures: []
            )
        }
    }

    private func performBatchImport(
        queued: [QueuedItem],
        totalCount: Int,
        initialFailures: [(Int, ImportFailure)]
    ) async -> ImportBatchResult {
        if Task.isCancelled {
            return ImportBatchResult(
                importedIDs: [],
                skippedDuplicates: 0,
                failures: initialFailures.sorted { $0.0 < $1.0 }.map(\.1)
            )
        }
        var outcomes: [(Int, ItemOutcome)] = initialFailures.map { ($0.0, .failed($0.1)) }
        var remainingQueue = queued

        if !remainingQueue.isEmpty {
            let baseDate = clock.now()
            let initialActiveCount = min(remainingQueue.count, maxConcurrentImports)
            let seeds = remainingQueue.enumerated().map { idx, entry in
                PlaceholderSeed(
                    id: entry.id,
                    relativePath: "",
                    fingerprint: "",
                    title: entry.fallbackTitle,
                    format: entry.format.displayLabel,
                    isVideo: entry.format.isVideo,
                    dateAdded: baseDate.addingTimeInterval(Double(totalCount - entry.originalIndex) * 0.001),
                    importState: idx < initialActiveCount ? .importing(0) : .waiting
                )
            }

            // Register active IDs before suspending so a concurrent LibrarySync never purges the batch as orphans.
            for entry in remainingQueue {
                activeItemIDs.insert(entry.id)
            }
            do {
                try await dataActor.insertPlaceholders(seeds)
                notifyStructureImmediately()
            } catch {
                for entry in remainingQueue {
                    activeItemIDs.remove(entry.id)
                    outcomes.append((
                        entry.originalIndex,
                        .failed(ImportFailure(filename: entry.filename, reason: ImportFailureReason.from(error)))
                    ))
                }
                remainingQueue.removeAll()
            }
        }

        if !remainingQueue.isEmpty {
            let concurrency = min(maxConcurrentImports, remainingQueue.count)
            var nextIndex = 0
            let queueSnapshot = remainingQueue

            await withTaskGroup(of: (Int, ItemOutcome).self) { group in
                while nextIndex < concurrency && !Task.isCancelled {
                    let entry = queueSnapshot[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        let outcome = await self.processQueuedItem(entry)
                        return (entry.originalIndex, outcome)
                    }
                }

                while let completed = await group.next() {
                    outcomes.append(completed)
                    if !Task.isCancelled && nextIndex < queueSnapshot.count {
                        let entry = queueSnapshot[nextIndex]
                        nextIndex += 1
                        group.addTask {
                            let outcome = await self.processQueuedItem(entry)
                            return (entry.originalIndex, outcome)
                        }
                    }
                }
            }

            // Clean up any placeholders that were never started due to cancellation.
            if nextIndex < queueSnapshot.count {
                let unstartedIDs = queueSnapshot[nextIndex...].map(\.id)
                for id in unstartedIDs {
                    activeItemIDs.remove(id)
                    onImportProgress(id, nil)
                }
                try? await dataActor.deleteItems(ids: unstartedIDs)
                hasUnnotifiedStructuralChanges = true
            }
        }

        flushStructuralNotification()

        outcomes.sort { $0.0 < $1.0 }
        var importedIDs: [UUID] = []
        var skippedDuplicates = 0
        var failures: [ImportFailure] = []
        for (_, outcome) in outcomes {
            switch outcome {
            case .imported(let id):
                importedIDs.append(id)
            case .duplicate:
                skippedDuplicates += 1
            case .failed(let failure):
                failures.append(failure)
            case .cancelled:
                break
            }
        }

        return ImportBatchResult(
            importedIDs: importedIDs,
            skippedDuplicates: skippedDuplicates,
            failures: failures
        )
    }

    private func reserveFingerprint(_ fingerprint: String) async -> Bool {
        if inFlightFingerprints.contains(fingerprint) {
            return false
        }
        inFlightFingerprints.insert(fingerprint)
        if (try? await dataActor.containsReadyFingerprint(fingerprint)) == true {
            inFlightFingerprints.remove(fingerprint)
            return false
        }
        return true
    }

    private func registerInFlightRelativePath(_ relativePath: String) {
        inFlightRelativePaths.insert(relativePath)
    }

    private func markItemFinalized(id: UUID, relativePath: String, fingerprint: String) {
        inFlightRelativePaths.remove(relativePath)
        inFlightFingerprints.remove(fingerprint)
        activeItemIDs.remove(id)
        onImportProgress(id, nil)
        notifyStructureThrottled()
    }

    private func markItemRemoved(
        id: UUID,
        relativePath: String?,
        fingerprint: String?,
        cancelled: Bool
    ) {
        if let relativePath {
            inFlightRelativePaths.remove(relativePath)
        }
        if let fingerprint {
            inFlightFingerprints.remove(fingerprint)
        }
        activeItemIDs.remove(id)
        onImportProgress(id, nil)
        if cancelled {
            hasUnnotifiedStructuralChanges = true
        } else {
            notifyStructureThrottled()
        }
    }

    private nonisolated func makeProgressThrottler(itemID: UUID) -> @Sendable (Double) -> Void {
        struct ProgressThrottle {
            // Caller already emitted initial 0.0 progress before starting the item.
            var lastProgress: Double = 0
            var lastEmitted: ContinuousClock.Instant?
        }
        let throttle = Mutex(ProgressThrottle())
        let emitProgress = self.onImportProgress
        let minInterval = self.progressMinInterval

        return { progress in
            let clamped = progress.isFinite ? min(max(progress, 0), 1) : 0
            let shouldEmit = throttle.withLock { state -> Bool in
                guard clamped > state.lastProgress else { return false }
                let now = ContinuousClock.now
                let isCompletion = clamped >= 1.0
                let movedEnough = clamped - state.lastProgress >= 0.005
                let timeElapsed = state.lastEmitted.map { $0.duration(to: now) >= minInterval } ?? true
                guard isCompletion || (movedEnough && timeElapsed) else { return false }
                state.lastProgress = clamped
                state.lastEmitted = now
                return true
            }
            if shouldEmit {
                emitProgress(itemID, clamped)
            }
        }
    }

    private nonisolated func processQueuedItem(_ entry: QueuedItem) async -> ItemOutcome {
        if Task.isCancelled {
            try? await dataActor.deleteItem(id: entry.id)
            await markItemRemoved(id: entry.id, relativePath: nil, fingerprint: nil, cancelled: true)
            return .cancelled
        }

        onImportProgress(entry.id, 0)
        let throttledProgress = makeProgressThrottler(itemID: entry.id)

        let sourceURL: URL
        let preferredFilename: String
        let isDeferredTempFile: Bool
        var resolvedFormat = entry.format
        var resolvedFallbackTitle = entry.fallbackTitle

        switch entry.payload {
        case .direct(let url):
            sourceURL = url
            preferredFilename = url.lastPathComponent
            isDeferredTempFile = false

        case .deferred(let prepareFile):
            isDeferredTempFile = true
            do {
                let stagedURL = try await prepareFile { fraction in
                    // Reserve 0.0...0.95 for deferred export (e.g. Photos/iCloud), 1.0 on atomic move.
                    let scaled = fraction.isFinite ? min(max(fraction, 0), 1) * 0.95 : 0
                    throttledProgress(scaled)
                }
                guard let actualFormat = SupportedMediaFormat(url: stagedURL) else {
                    try? FileManager.default.removeItem(at: stagedURL)
                    try? await dataActor.deleteItem(id: entry.id)
                    await markItemRemoved(id: entry.id, relativePath: nil, fingerprint: nil, cancelled: false)
                    return .failed(
                        ImportFailure(
                            filename: stagedURL.lastPathComponent,
                            reason: .unsupportedFormat(stagedURL.pathExtension.uppercased())
                        )
                    )
                }
                sourceURL = stagedURL
                preferredFilename = stagedURL.lastPathComponent
                resolvedFormat = actualFormat
                let stagedTitle = Self.fallbackTitle(for: stagedURL)
                if !stagedTitle.isEmpty {
                    resolvedFallbackTitle = stagedTitle
                }
            } catch is CancellationError {
                try? await dataActor.deleteItem(id: entry.id)
                await markItemRemoved(id: entry.id, relativePath: nil, fingerprint: nil, cancelled: true)
                return .cancelled
            } catch {
                try? await dataActor.deleteItem(id: entry.id)
                await markItemRemoved(id: entry.id, relativePath: nil, fingerprint: nil, cancelled: false)
                return .failed(ImportFailure(filename: entry.filename, reason: ImportFailureReason.from(error)))
            }
        }

        var movedDeferredTempFile = false
        defer {
            if isDeferredTempFile && !movedDeferredTempFile {
                try? FileManager.default.removeItem(at: sourceURL)
            }
        }

        let reservedFingerprint = Mutex<String?>(nil)
        let disposition: FileImportDisposition
        do {
            disposition = try await fileStore.importFileIntoDocuments(
                from: sourceURL,
                preferredFilename: preferredFilename,
                moveIfPossible: isDeferredTempFile,
                shouldImport: { [self] fingerprint in
                    guard await self.reserveFingerprint(fingerprint) else { return false }
                    reservedFingerprint.withLock { $0 = fingerprint }
                    return true
                },
                onProgress: throttledProgress
            )
        } catch is CancellationError {
            let fp = reservedFingerprint.withLock { $0 }
            try? await dataActor.deleteItem(id: entry.id)
            await markItemRemoved(id: entry.id, relativePath: nil, fingerprint: fp, cancelled: true)
            return .cancelled
        } catch {
            let fp = reservedFingerprint.withLock { $0 }
            try? await dataActor.deleteItem(id: entry.id)
            await markItemRemoved(id: entry.id, relativePath: nil, fingerprint: fp, cancelled: false)
            return .failed(ImportFailure(filename: preferredFilename, reason: ImportFailureReason.from(error)))
        }

        let relativePath: String
        let fingerprint: String
        switch disposition {
        case .duplicate:
            try? await dataActor.deleteItem(id: entry.id)
            await markItemRemoved(id: entry.id, relativePath: nil, fingerprint: nil, cancelled: false)
            return .duplicate
        case .imported(let path, let fp):
            movedDeferredTempFile = true
            relativePath = path
            fingerprint = fp
        }

        await registerInFlightRelativePath(relativePath)

        let copiedURL = fileStore.mediaURL(forRelativePath: relativePath)
        let metadata: MediaMetadata
        do {
            metadata = try await mediaInspector.inspect(url: copiedURL)
        } catch is CancellationError {
            try? fileStore.deleteFile(atRelativePath: relativePath)
            try? await dataActor.deleteItem(id: entry.id)
            await markItemRemoved(id: entry.id, relativePath: relativePath, fingerprint: fingerprint, cancelled: true)
            return .cancelled
        } catch {
            try? fileStore.deleteFile(atRelativePath: relativePath)
            try? await dataActor.deleteItem(id: entry.id)
            await markItemRemoved(id: entry.id, relativePath: relativePath, fingerprint: fingerprint, cancelled: false)
            return .failed(ImportFailure(filename: preferredFilename, reason: ImportFailureReason.from(error)))
        }

        let artworkFilename = saveArtworkIfPresent(metadata.artworkData, itemID: entry.id)

        do {
            try await dataActor.finalizeImport(
                id: entry.id,
                relativePath: relativePath,
                fingerprint: fingerprint,
                title: metadata.title ?? resolvedFallbackTitle,
                format: resolvedFormat.displayLabel,
                isVideo: metadata.isVideo,
                duration: metadata.duration,
                artworkFile: artworkFilename
            )
            await markItemFinalized(id: entry.id, relativePath: relativePath, fingerprint: fingerprint)
            return .imported(entry.id)
        } catch {
            try? fileStore.deleteFile(atRelativePath: relativePath)
            if let artworkFilename {
                try? fileStore.deleteArtwork(filename: artworkFilename)
            }
            try? await dataActor.deleteItem(id: entry.id)
            await markItemRemoved(id: entry.id, relativePath: relativePath, fingerprint: fingerprint, cancelled: false)
            return .failed(ImportFailure(filename: preferredFilename, reason: .unreadableFile))
        }
    }

    /// Imports a media file that already lives inside `Documents/` (e.g., dropped via Files app or moved from `Incoming/`).
    func importExistingDocumentFile(
        relativePath: String,
        fingerprint: String,
        dateAdded: Date? = nil,
        notify: Bool = true
    ) async -> Result<UUID, ImportFailure> {
        let url = fileStore.mediaURL(forRelativePath: relativePath)
        let filename = url.lastPathComponent

        guard let format = SupportedMediaFormat(url: url) else {
            return .failure(
                ImportFailure(
                    filename: filename,
                    reason: .unsupportedFormat(url.pathExtension.uppercased())
                )
            )
        }

        let metadata: MediaMetadata
        do {
            metadata = try await mediaInspector.inspect(url: url)
        } catch {
            return .failure(ImportFailure(filename: filename, reason: ImportFailureReason.from(error)))
        }

        let id = UUID()
        let artworkFilename = saveArtworkIfPresent(metadata.artworkData, itemID: id)

        do {
            try await dataActor.insertReadyItem(
                id: id,
                relativePath: relativePath,
                fingerprint: fingerprint,
                title: metadata.title ?? Self.fallbackTitle(for: url),
                format: format.displayLabel,
                isVideo: metadata.isVideo,
                duration: metadata.duration,
                artworkFile: artworkFilename,
                dateAdded: dateAdded ?? clock.now()
            )
            if notify {
                onLibraryChanged()
            }
            return .success(id)
        } catch {
            if let artworkFilename {
                try? fileStore.deleteArtwork(filename: artworkFilename)
            }
            return .failure(ImportFailure(filename: filename, reason: .unreadableFile))
        }
    }

    private nonisolated func saveArtworkIfPresent(_ data: Data?, itemID: UUID) -> String? {
        guard let data, !data.isEmpty else { return nil }
        let filename = "\(itemID.uuidString).jpg"
        return try? fileStore.saveArtwork(data, filename: filename)
    }

    private static func fallbackTitle(for url: URL) -> String {
        let stem = url.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stem.isEmpty ? url.lastPathComponent : stem
    }
}
