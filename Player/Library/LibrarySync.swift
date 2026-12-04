import Foundation
import SwiftData

struct LibrarySyncResult: Equatable, Sendable {
    let addedIDs: [UUID]
    let incomingAddedIDs: [UUID]
    let renamedIDs: [UUID]
    let removedIDs: [UUID]
    let purgedOrphans: Bool
    let failures: [ImportFailure]

    init(
        addedIDs: [UUID],
        incomingAddedIDs: [UUID],
        renamedIDs: [UUID],
        removedIDs: [UUID],
        purgedOrphans: Bool = false,
        failures: [ImportFailure]
    ) {
        self.addedIDs = addedIDs
        self.incomingAddedIDs = incomingAddedIDs
        self.renamedIDs = renamedIDs
        self.removedIDs = removedIDs
        self.purgedOrphans = purgedOrphans
        self.failures = failures
    }

    var hasChanges: Bool {
        purgedOrphans || !addedIDs.isEmpty || !renamedIDs.isEmpty || !removedIDs.isEmpty
    }

    static let empty = LibrarySyncResult(
        addedIDs: [],
        incomingAddedIDs: [],
        renamedIDs: [],
        removedIDs: [],
        purgedOrphans: false,
        failures: []
    )
}

actor LibrarySync {
    private let fileStore: any FileStoreProtocol
    private let importService: ImportService
    private let clock: any ClockProtocol
    private let dataActor: LibraryDataActor
    private let onLibraryChanged: @Sendable () -> Void
    private let notifyInterval: Duration

    private var inFlightTask: Task<LibrarySyncResult, Never>?
    private var hasPendingResync = false
    private var lastNotify: ContinuousClock.Instant?
    private var hasUnnotifiedChanges = false
    private var trailingNotifyTask: Task<Void, Never>?

    init(
        dataActor: LibraryDataActor,
        fileStore: any FileStoreProtocol,
        importService: ImportService,
        clock: any ClockProtocol,
        onLibraryChanged: @escaping @Sendable () -> Void = {},
        notifyInterval: Duration = .milliseconds(250)
    ) {
        self.dataActor = dataActor
        self.fileStore = fileStore
        self.importService = importService
        self.clock = clock
        self.onLibraryChanged = onLibraryChanged
        self.notifyInterval = notifyInterval
    }

    init(
        modelContainer: ModelContainer,
        fileStore: any FileStoreProtocol,
        importService: ImportService,
        clock: any ClockProtocol,
        onLibraryChanged: @escaping @Sendable () -> Void = {},
        notifyInterval: Duration = .milliseconds(250)
    ) {
        self.init(
            dataActor: LibraryDataActor(modelContainer: modelContainer),
            fileStore: fileStore,
            importService: importService,
            clock: clock,
            onLibraryChanged: onLibraryChanged,
            notifyInterval: notifyInterval
        )
    }

    private func scheduleThrottledNotify() {
        let now = ContinuousClock.now
        if let last = lastNotify {
            let elapsed = last.duration(to: now)
            if elapsed >= notifyInterval {
                trailingNotifyTask?.cancel()
                trailingNotifyTask = nil
                hasUnnotifiedChanges = false
                lastNotify = now
                onLibraryChanged()
            } else {
                hasUnnotifiedChanges = true
                if trailingNotifyTask == nil {
                    let remaining = notifyInterval - elapsed
                    trailingNotifyTask = Task { [weak self] in
                        try? await Task.sleep(for: remaining)
                        guard !Task.isCancelled else { return }
                        await self?.flushPendingNotification()
                    }
                }
            }
        } else {
            // Defer the first notification inside a sync pass up to `notifyInterval` so fast
            // passes emit a single coalesced reload at the end while slow passes still stream.
            hasUnnotifiedChanges = true
            lastNotify = now
            if trailingNotifyTask == nil {
                let delay = notifyInterval
                trailingNotifyTask = Task { [weak self] in
                    try? await Task.sleep(for: delay)
                    guard !Task.isCancelled else { return }
                    await self?.flushPendingNotification()
                }
            }
        }
    }

    private func flushPendingNotification() {
        trailingNotifyTask?.cancel()
        trailingNotifyTask = nil
        guard hasUnnotifiedChanges else { return }
        hasUnnotifiedChanges = false
        lastNotify = ContinuousClock.now
        onLibraryChanged()
    }

    /// Runs a serialized sync. Overlapping callers coalesce cleanly onto the in-flight pass.
    func sync() async -> LibrarySyncResult {
        if let existing = inFlightTask {
            hasPendingResync = true
            let firstResult = await existing.value
            if hasPendingResync {
                hasPendingResync = false
                return await sync()
            }
            return firstResult
        }

        let task = Task {
            let result = await self.performSyncPass()
            self.clearInFlightTask()
            return result
        }
        inFlightTask = task
        return await task.value
    }

    private func clearInFlightTask() {
        inFlightTask = nil
    }

    private func performSyncPass() async -> LibrarySyncResult {
        var failures: [ImportFailure] = []
        var incomingMovedPaths = Set<String>()

        // 1. Drain files handed over by the Share Extension in App Group Incoming/.
        if let incomingURLs = try? fileStore.listIncomingFiles() {
            for incomingURL in incomingURLs {
                let filename = incomingURL.lastPathComponent
                guard SupportedMediaFormat(url: incomingURL) != nil else {
                    failures.append(
                        ImportFailure(
                            filename: filename,
                            reason: .unsupportedFormat(incomingURL.pathExtension.uppercased())
                        )
                    )
                    try? fileStore.deleteIncomingFile(at: incomingURL)
                    continue
                }

                do {
                    let movedRelativePath = try await fileStore.moveIncomingToDocuments(from: incomingURL)
                    incomingMovedPaths.insert(movedRelativePath)
                } catch {
                    failures.append(ImportFailure(filename: filename, reason: ImportFailureReason.from(error)))
                }
            }
        }

        // 2. Read Documents/ and DB snapshots. Abort without mutating if either fails so transient errors never wipe data.
        let allDiskPaths: [String]
        let existingSnapshots: [MediaItemSyncSnapshot]
        do {
            allDiskPaths = try fileStore.listFilesInDocuments()
            existingSnapshots = try await dataActor.allItemSnapshots()
        } catch {
            return LibrarySyncResult(
                addedIDs: [],
                incomingAddedIDs: [],
                renamedIDs: [],
                removedIDs: [],
                failures: failures
            )
        }

        let activeImports = await importService.activeSnapshot()

        // 3. Purge stale .waiting/.importing rows left behind by a previous crash or force-quit.
        var purgedOrphans = false
        let orphanedPlaceholderIDs = existingSnapshots
            .filter { $0.importState != .ready && !activeImports.itemIDs.contains($0.id) }
            .map(\.id)
        if !orphanedPlaceholderIDs.isEmpty {
            if (try? await dataActor.deleteItems(ids: orphanedPlaceholderIDs)) != nil {
                purgedOrphans = true
            }
        }

        let playableDiskPaths = allDiskPaths.filter {
            SupportedMediaFormat(url: fileStore.mediaURL(forRelativePath: $0)) != nil
        }
        let diskPathSet = Set(playableDiskPaths)

        let readySnapshots = existingSnapshots.filter { $0.importState == .ready }
        var knownRelativePaths = activeImports.relativePaths
        var presentFingerprints = activeImports.fingerprints
        var missingByFingerprint: [String: [MediaItemSyncSnapshot]] = [:]
        var missingSnapshots: [MediaItemSyncSnapshot] = []

        for snapshot in readySnapshots {
            if diskPathSet.contains(snapshot.relativePath) {
                knownRelativePaths.insert(snapshot.relativePath)
                if !snapshot.fingerprint.isEmpty {
                    presentFingerprints.insert(snapshot.fingerprint)
                }
            } else {
                missingSnapshots.append(snapshot)
                if !snapshot.fingerprint.isEmpty {
                    missingByFingerprint[snapshot.fingerprint, default: []].append(snapshot)
                }
            }
        }

        // 4. Reconcile untracked files on disk: match renames by fingerprint, skip duplicates, import new files.
        var addedIDs: [UUID] = []
        var incomingAddedIDs: [UUID] = []
        var renamedIDs: [UUID] = []
        var matchedMissingIDs = Set<UUID>()

        let untrackedPaths = playableDiskPaths.filter { !knownRelativePaths.contains($0) }
        let baseDate = clock.now()
        lastNotify = nil
        hasUnnotifiedChanges = false
        trailingNotifyTask?.cancel()
        trailingNotifyTask = nil

        if purgedOrphans {
            scheduleThrottledNotify()
        }

        for (index, relativePath) in untrackedPaths.enumerated() {
            let fileURL = fileStore.mediaURL(forRelativePath: relativePath)
            let isFromIncoming = incomingMovedPaths.contains(relativePath)

            let fingerprint: String
            do {
                fingerprint = try await fileStore.fingerprint(for: fileURL)
            } catch {
                if isFromIncoming {
                    try? fileStore.deleteFile(atRelativePath: relativePath)
                }
                failures.append(ImportFailure(filename: fileURL.lastPathComponent, reason: ImportFailureReason.from(error)))
                continue
            }

            // Check present/in-flight fingerprints BEFORE missingByFingerprint so an active import's
            // newly moved file in Documents/ can never be hijacked by a previously deleted row.
            if presentFingerprints.contains(fingerprint) {
                if isFromIncoming {
                    try? fileStore.deleteFile(atRelativePath: relativePath)
                }
                continue
            }

            if var candidates = missingByFingerprint[fingerprint], !candidates.isEmpty {
                let matched = candidates.removeFirst()
                do {
                    try await dataActor.updateRelativePath(id: matched.id, newRelativePath: relativePath)
                    missingByFingerprint[fingerprint] = candidates
                    matchedMissingIDs.insert(matched.id)
                    presentFingerprints.insert(fingerprint)
                    renamedIDs.append(matched.id)
                    scheduleThrottledNotify()
                } catch {
                    failures.append(ImportFailure(filename: fileURL.lastPathComponent, reason: .unreadableFile))
                }
                continue
            }

            let timestamp = baseDate.addingTimeInterval(Double(untrackedPaths.count - index) * 0.001)
            let result = await importService.importExistingDocumentFile(
                relativePath: relativePath,
                fingerprint: fingerprint,
                dateAdded: timestamp,
                notify: false
            )
            switch result {
            case .success(let newID):
                presentFingerprints.insert(fingerprint)
                addedIDs.append(newID)
                if isFromIncoming {
                    incomingAddedIDs.append(newID)
                }
                scheduleThrottledNotify()
            case .failure(let failure):
                if isFromIncoming {
                    try? fileStore.deleteFile(atRelativePath: relativePath)
                }
                failures.append(failure)
            }
        }

        // 5. Remove MediaItems (and cascaded QueueEntry rows) whose files are gone in one batch, then clean up artwork.
        let toRemove = missingSnapshots.filter { !matchedMissingIDs.contains($0.id) }
        var removedIDs: [UUID] = []
        if !toRemove.isEmpty {
            do {
                try await dataActor.deleteItems(ids: toRemove.map(\.id))
                removedIDs = toRemove.map(\.id)
                for snapshot in toRemove {
                    if let artworkFile = snapshot.artworkFile {
                        try? fileStore.deleteArtwork(filename: artworkFile)
                    }
                }
            } catch {
                // Fall back to per-item deletion if batch delete fails on multiple items.
                if toRemove.count > 1 {
                    for snapshot in toRemove {
                        do {
                            try await dataActor.deleteItem(id: snapshot.id)
                            if let artworkFile = snapshot.artworkFile {
                                try? fileStore.deleteArtwork(filename: artworkFile)
                            }
                            removedIDs.append(snapshot.id)
                        } catch {
                            continue
                        }
                    }
                }
            }
        }

        if !removedIDs.isEmpty {
            hasUnnotifiedChanges = true
        }
        flushPendingNotification()

        return LibrarySyncResult(
            addedIDs: addedIDs,
            incomingAddedIDs: incomingAddedIDs,
            renamedIDs: renamedIDs,
            removedIDs: removedIDs,
            purgedOrphans: purgedOrphans,
            failures: failures
        )
    }
}
