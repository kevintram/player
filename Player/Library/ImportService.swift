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

actor ImportService {
    private let fileStore: any FileStoreProtocol
    private let mediaInspector: any MediaInspectorProtocol
    private let clock: any ClockProtocol
    private let dataActor: LibraryDataActor
    private let onLibraryChanged: @Sendable () -> Void
    private let onImportProgress: @Sendable (UUID, Double?) -> Void
    private let structuralNotifyInterval: Duration
    private let progressMinInterval: Duration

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
        progressMinInterval: Duration = .milliseconds(66)
    ) {
        self.dataActor = dataActor
        self.fileStore = fileStore
        self.mediaInspector = mediaInspector
        self.clock = clock
        self.onLibraryChanged = onLibraryChanged
        self.onImportProgress = onImportProgress
        self.structuralNotifyInterval = structuralNotifyInterval
        self.progressMinInterval = progressMinInterval
    }

    init(
        modelContainer: ModelContainer,
        fileStore: any FileStoreProtocol,
        mediaInspector: any MediaInspectorProtocol,
        clock: any ClockProtocol,
        onLibraryChanged: @escaping @Sendable () -> Void = {},
        onImportProgress: @escaping @Sendable (UUID, Double?) -> Void = { _, _ in },
        structuralNotifyInterval: Duration = .milliseconds(150),
        progressMinInterval: Duration = .milliseconds(66)
    ) {
        self.init(
            dataActor: LibraryDataActor(modelContainer: modelContainer),
            fileStore: fileStore,
            mediaInspector: mediaInspector,
            clock: clock,
            onLibraryChanged: onLibraryChanged,
            onImportProgress: onImportProgress,
            structuralNotifyInterval: structuralNotifyInterval,
            progressMinInterval: progressMinInterval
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

    func importFiles(urls: [URL]) async -> ImportBatchResult {
        guard !urls.isEmpty else {
            return ImportBatchResult(importedIDs: [], skippedDuplicates: 0, failures: [])
        }
        return await PerformanceSignposts.measureAsync(PerformanceSignposts.batchImport) {
            await performImportFiles(urls: urls)
        }
    }

    private func performImportFiles(urls: [URL]) async -> ImportBatchResult {
        var importedIDs: [UUID] = []
        var skippedDuplicates = 0
        var failures: [ImportFailure] = []

        struct QueuedFile {
            let id: UUID
            let url: URL
            let format: SupportedMediaFormat
            let fallbackTitle: String
        }

        var queued: [QueuedFile] = []
        var seeds: [PlaceholderSeed] = []
        let baseDate = clock.now()

        // First validate types and insert placeholders in a single batched transaction so picked files appear immediately.
        for (index, url) in urls.enumerated() {
            let filename = url.lastPathComponent
            guard let format = SupportedMediaFormat(url: url) else {
                failures.append(
                    ImportFailure(
                        filename: filename,
                        reason: .unsupportedFormat(url.pathExtension.uppercased())
                    )
                )
                continue
            }

            let id = UUID()
            let fallbackTitle = Self.fallbackTitle(for: url)
            let timestamp = baseDate.addingTimeInterval(Double(urls.count - index) * 0.001)
            let initialState: ImportState = queued.isEmpty ? .importing(0) : .waiting

            seeds.append(
                PlaceholderSeed(
                    id: id,
                    relativePath: "",
                    fingerprint: "",
                    title: fallbackTitle,
                    format: format.displayLabel,
                    isVideo: format.isVideo,
                    dateAdded: timestamp,
                    importState: initialState
                )
            )
            queued.append(QueuedFile(id: id, url: url, format: format, fallbackTitle: fallbackTitle))
        }

        if !seeds.isEmpty {
            // Register active IDs before suspending so a concurrent LibrarySync never purges the batch as orphans.
            for entry in queued {
                activeItemIDs.insert(entry.id)
            }
            do {
                try await dataActor.insertPlaceholders(seeds)
                notifyStructureImmediately()
            } catch {
                for entry in queued {
                    activeItemIDs.remove(entry.id)
                    failures.append(ImportFailure(filename: entry.url.lastPathComponent, reason: ImportFailureReason.from(error)))
                }
                queued.removeAll()
            }
        }

        var knownFingerprints = Set<String>()

        func cancelRemaining(from startIndex: Int) async {
            let remainingIDs = queued[startIndex...].map(\.id)
            for id in remainingIDs {
                activeItemIDs.remove(id)
                onImportProgress(id, nil)
            }
            try? await dataActor.deleteItems(ids: remainingIDs)
            hasUnnotifiedStructuralChanges = true
        }

        for (index, entry) in queued.enumerated() {
            if Task.isCancelled {
                await cancelRemaining(from: index)
                break
            }

            let filename = entry.url.lastPathComponent
            onImportProgress(entry.id, 0)

            let fingerprint: String
            do {
                fingerprint = try await fileStore.fingerprint(for: entry.url)
            } catch is CancellationError {
                await cancelRemaining(from: index)
                break
            } catch {
                activeItemIDs.remove(entry.id)
                onImportProgress(entry.id, nil)
                try? await dataActor.deleteItem(id: entry.id)
                notifyStructureThrottled()
                failures.append(ImportFailure(filename: filename, reason: ImportFailureReason.from(error)))
                continue
            }

            // Re-check persisted fingerprints via an indexed O(log N) lookup so concurrent batches never duplicate.
            var isDuplicate = knownFingerprints.contains(fingerprint) || inFlightFingerprints.contains(fingerprint)
            if !isDuplicate, (try? await dataActor.containsReadyFingerprint(fingerprint)) == true {
                knownFingerprints.insert(fingerprint)
                isDuplicate = true
            }

            if isDuplicate {
                activeItemIDs.remove(entry.id)
                onImportProgress(entry.id, nil)
                try? await dataActor.deleteItem(id: entry.id)
                notifyStructureThrottled()
                skippedDuplicates += 1
                continue
            }

            inFlightFingerprints.insert(fingerprint)

            let relativePath: String
            do {
                relativePath = try await copyWithThrottledProgress(
                    itemID: entry.id,
                    sourceURL: entry.url,
                    preferredFilename: filename
                )
            } catch is CancellationError {
                inFlightFingerprints.remove(fingerprint)
                await cancelRemaining(from: index)
                break
            } catch {
                inFlightFingerprints.remove(fingerprint)
                activeItemIDs.remove(entry.id)
                onImportProgress(entry.id, nil)
                try? await dataActor.deleteItem(id: entry.id)
                notifyStructureThrottled()
                failures.append(ImportFailure(filename: filename, reason: ImportFailureReason.from(error)))
                continue
            }

            inFlightRelativePaths.insert(relativePath)

            let copiedURL = fileStore.mediaURL(forRelativePath: relativePath)
            let metadata: MediaMetadata
            do {
                metadata = try await mediaInspector.inspect(url: copiedURL)
            } catch is CancellationError {
                try? fileStore.deleteFile(atRelativePath: relativePath)
                inFlightRelativePaths.remove(relativePath)
                inFlightFingerprints.remove(fingerprint)
                await cancelRemaining(from: index)
                break
            } catch {
                try? fileStore.deleteFile(atRelativePath: relativePath)
                inFlightRelativePaths.remove(relativePath)
                inFlightFingerprints.remove(fingerprint)
                activeItemIDs.remove(entry.id)
                onImportProgress(entry.id, nil)
                try? await dataActor.deleteItem(id: entry.id)
                notifyStructureThrottled()
                failures.append(ImportFailure(filename: filename, reason: ImportFailureReason.from(error)))
                continue
            }

            let artworkFilename = saveArtworkIfPresent(metadata.artworkData, itemID: entry.id)

            do {
                try await dataActor.finalizeImport(
                    id: entry.id,
                    relativePath: relativePath,
                    fingerprint: fingerprint,
                    title: metadata.title ?? entry.fallbackTitle,
                    isVideo: metadata.isVideo,
                    duration: metadata.duration,
                    artworkFile: artworkFilename
                )
                knownFingerprints.insert(fingerprint)
                inFlightRelativePaths.remove(relativePath)
                inFlightFingerprints.remove(fingerprint)
                activeItemIDs.remove(entry.id)
                onImportProgress(entry.id, nil)
                importedIDs.append(entry.id)
                notifyStructureThrottled()
            } catch {
                try? fileStore.deleteFile(atRelativePath: relativePath)
                if let artworkFilename {
                    try? fileStore.deleteArtwork(filename: artworkFilename)
                }
                inFlightRelativePaths.remove(relativePath)
                inFlightFingerprints.remove(fingerprint)
                activeItemIDs.remove(entry.id)
                onImportProgress(entry.id, nil)
                try? await dataActor.deleteItem(id: entry.id)
                notifyStructureThrottled()
                failures.append(ImportFailure(filename: filename, reason: .unreadableFile))
            }
        }

        flushStructuralNotification()

        return ImportBatchResult(
            importedIDs: importedIDs,
            skippedDuplicates: skippedDuplicates,
            failures: failures
        )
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

    private func copyWithThrottledProgress(
        itemID: UUID,
        sourceURL: URL,
        preferredFilename: String
    ) async throws -> String {
        struct ProgressThrottle {
            // Caller already emitted initial 0.0 progress before starting the copy.
            var lastProgress: Double = 0
            var lastEmitted: ContinuousClock.Instant?
        }
        let throttle = Mutex(ProgressThrottle())
        let emitProgress = self.onImportProgress
        let minInterval = self.progressMinInterval

        return try await fileStore.copyIntoDocuments(
            from: sourceURL,
            preferredFilename: preferredFilename
        ) { progress in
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

    private func saveArtworkIfPresent(_ data: Data?, itemID: UUID) -> String? {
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
