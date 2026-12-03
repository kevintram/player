import Dispatch
import Foundation
import SwiftData

struct MediaItemSyncSnapshot: Sendable {
    let id: UUID
    let relativePath: String
    let fingerprint: String
    let artworkFile: String?
    let importState: ImportState
}

struct PlaceholderSeed: Sendable {
    let id: UUID
    let relativePath: String
    let fingerprint: String
    let title: String
    let format: String
    let isVideo: Bool
    let dateAdded: Date
    let importState: ImportState
}

/// Serialized off-main-thread SwiftData actor backed by a dedicated `DispatchSerialQueue`
/// `SerialExecutor` so `@MainActor` callers never execute or block on the main thread
/// (avoiding `@ModelActor`'s synchronous `DefaultSerialModelExecutor` behavior).
actor LibraryDataActor {
    private let executor: DispatchSerialQueue
    private let modelContext: ModelContext

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        executor.asUnownedSerialExecutor()
    }

    init(modelContainer: ModelContainer) {
        self.executor = DispatchSerialQueue(
            label: "com.kevintram.player.librarydata",
            qos: .userInitiated
        )
        let context = ModelContext(modelContainer)
        context.autosaveEnabled = false
        self.modelContext = context
    }

    /// Runs a mutating block and guarantees uncommitted changes are rolled back on any thrown error.
    private func performWrite<T>(_ body: () throws -> T) throws -> T {
        defer {
            if modelContext.hasChanges {
                modelContext.rollback()
            }
        }
        let result = try body()
        if modelContext.hasChanges {
            try modelContext.save()
        }
        return result
    }

    func existingFingerprints() throws -> Set<String> {
        let readyRaw = MediaItem.readyStatusRaw
        let predicate = #Predicate<MediaItem> {
            $0.importStatusRaw == readyRaw && $0.fingerprint != ""
        }
        var descriptor = FetchDescriptor<MediaItem>(predicate: predicate)
        descriptor.propertiesToFetch = [\.fingerprint]
        let items = try modelContext.fetch(descriptor)
        return Set(items.map(\.fingerprint))
    }

    func containsReadyFingerprint(_ fingerprint: String) throws -> Bool {
        guard !fingerprint.isEmpty else { return false }
        let readyRaw = MediaItem.readyStatusRaw
        let predicate = #Predicate<MediaItem> {
            $0.fingerprint == fingerprint && $0.importStatusRaw == readyRaw
        }
        let descriptor = FetchDescriptor<MediaItem>(predicate: predicate)
        return try modelContext.fetchCount(descriptor) > 0
    }

    func allItemSnapshots() throws -> [MediaItemSyncSnapshot] {
        let items = try modelContext.fetch(FetchDescriptor<MediaItem>())
        return items.map { item in
            MediaItemSyncSnapshot(
                id: item.id,
                relativePath: item.relativePath,
                fingerprint: item.fingerprint,
                artworkFile: item.artworkFile,
                importState: item.importState
            )
        }
    }

    func fetchAllLibraryRecords() throws -> [MediaItemRecord] {
        let descriptor = FetchDescriptor<MediaItem>(
            sortBy: [SortDescriptor(\MediaItem.dateAdded, order: .reverse)]
        )
        let items = try modelContext.fetch(descriptor)
        return items.map(Self.record(from:))
    }

    func updatePlaybackProgress(id: UUID, position: Double, isPlayed: Bool) throws {
        try performWrite {
            guard let item = try fetchItem(id: id) else { return }
            item.position = position.isFinite ? max(0, position) : 0
            item.isPlayed = isPlayed
        }
    }

    func recordLastPlayed(id: UUID, playedAt: Date) throws {
        try performWrite {
            guard let item = try fetchItem(id: id) else { return }
            item.lastPlayedAt = playedAt
        }
    }

    // MARK: - Queue Operations

    func fetchQueueRecords() throws -> [QueueItemRecord] {
        let descriptor = FetchDescriptor<QueueEntry>(
            sortBy: [SortDescriptor(\QueueEntry.sortIndex, order: .forward)]
        )
        let entries = try modelContext.fetch(descriptor)
        return entries.compactMap { entry in
            guard let item = entry.item, item.importState == .ready else { return nil }
            return QueueItemRecord(
                entryID: entry.id,
                sortIndex: entry.sortIndex,
                item: Self.record(from: item)
            )
        }
    }

    func playNext(itemID: UUID) throws {
        try performWrite {
            guard let target = try fetchItem(id: itemID), target.importState == .ready else { return }

            var entries = try fetchSortedQueueEntries()
            for existing in entries where existing.item?.id == itemID {
                modelContext.delete(existing)
            }
            entries.removeAll { $0.item?.id == itemID }

            let newEntry = QueueEntry(item: target, sortIndex: 0)
            modelContext.insert(newEntry)
            entries.insert(newEntry, at: 0)
            reindex(entries)
        }
    }

    func playLast(itemID: UUID) throws {
        try performWrite {
            guard let target = try fetchItem(id: itemID), target.importState == .ready else { return }

            var entries = try fetchSortedQueueEntries()
            for existing in entries where existing.item?.id == itemID {
                modelContext.delete(existing)
            }
            entries.removeAll { $0.item?.id == itemID }

            let newEntry = QueueEntry(item: target, sortIndex: entries.count)
            modelContext.insert(newEntry)
            entries.append(newEntry)
            reindex(entries)
        }
    }

    func removeQueueEntry(entryID: UUID) throws {
        try performWrite {
            var entries = try fetchSortedQueueEntries()
            guard let index = entries.firstIndex(where: { $0.id == entryID }) else { return }
            let removed = entries.remove(at: index)
            modelContext.delete(removed)
            reindex(entries)
        }
    }

    func reorderQueue(entryIDs: [UUID]) throws {
        try performWrite {
            let entries = try fetchSortedQueueEntries()
            let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
            var ordered: [QueueEntry] = []
            var seen = Set<UUID>()
            for id in entryIDs {
                if let entry = byID[id] {
                    ordered.append(entry)
                    seen.insert(id)
                }
            }
            // Preserve any entries not present in the client list at the tail.
            for entry in entries where !seen.contains(entry.id) {
                ordered.append(entry)
            }
            reindex(ordered)
        }
    }

    func moveQueueEntry(from sourceIndex: Int, to destinationIndex: Int) throws {
        try performWrite {
            var entries = try fetchSortedQueueEntries()
                .filter { $0.item?.importState == .ready }
            guard entries.indices.contains(sourceIndex),
                  destinationIndex >= 0,
                  destinationIndex < entries.count,
                  sourceIndex != destinationIndex else {
                return
            }
            let moved = entries.remove(at: sourceIndex)
            entries.insert(moved, at: destinationIndex)
            reindex(entries)
        }
    }

    func clearQueue() throws {
        try performWrite {
            let entries = try fetchSortedQueueEntries()
            for entry in entries {
                modelContext.delete(entry)
            }
        }
    }

    func popNextQueueItem() throws -> MediaItemRecord? {
        try performWrite {
            var entries = try fetchSortedQueueEntries()
            while !entries.isEmpty {
                let first = entries.removeFirst()
                let item = first.item
                modelContext.delete(first)
                if let item, item.importState == .ready {
                    let record = Self.record(from: item)
                    reindex(entries)
                    return record
                }
            }
            return nil
        }
    }

    private func fetchSortedQueueEntries() throws -> [QueueEntry] {
        let descriptor = FetchDescriptor<QueueEntry>(
            sortBy: [SortDescriptor(\QueueEntry.sortIndex, order: .forward)]
        )
        return try modelContext.fetch(descriptor)
    }

    private func reindex(_ entries: [QueueEntry]) {
        for (index, entry) in entries.enumerated() {
            entry.sortIndex = index
        }
    }

    private static func record(from item: MediaItem) -> MediaItemRecord {
        MediaItemRecord(
            id: item.id,
            relativePath: item.relativePath,
            fingerprint: item.fingerprint,
            title: item.title,
            format: item.format,
            isVideo: item.isVideo,
            duration: item.duration,
            position: item.position,
            isPlayed: item.isPlayed,
            artworkFile: item.artworkFile,
            dateAdded: item.dateAdded,
            lastPlayedAt: item.lastPlayedAt,
            importState: item.importState
        )
    }

    func insertPlaceholders(_ seeds: [PlaceholderSeed]) throws {
        guard !seeds.isEmpty else { return }
        try performWrite {
            for seed in seeds {
                let item = MediaItem(
                    id: seed.id,
                    relativePath: seed.relativePath,
                    fingerprint: seed.fingerprint,
                    title: seed.title,
                    format: seed.format,
                    isVideo: seed.isVideo,
                    duration: 0,
                    position: 0,
                    isPlayed: false,
                    artworkFile: nil,
                    dateAdded: seed.dateAdded,
                    importState: seed.importState
                )
                modelContext.insert(item)
            }
        }
    }

    func updateImportState(id: UUID, state: ImportState) throws {
        try performWrite {
            guard let item = try fetchItem(id: id) else { return }
            if case .importing(let nextProgress) = state {
                if item.importState == .ready {
                    return
                }
                if case .importing(let currentProgress) = item.importState, nextProgress < currentProgress {
                    return
                }
            }
            item.importState = state
        }
    }

    func finalizeImport(
        id: UUID,
        relativePath: String,
        fingerprint: String,
        title: String,
        isVideo: Bool,
        duration: Double,
        artworkFile: String?
    ) throws {
        try performWrite {
            guard let item = try fetchItem(id: id) else { return }
            item.relativePath = relativePath
            item.fingerprint = fingerprint
            item.title = title
            item.isVideo = isVideo
            item.duration = duration.isFinite ? max(0, duration) : 0
            item.artworkFile = artworkFile
            item.importState = .ready
        }
    }

    func insertReadyItem(
        id: UUID,
        relativePath: String,
        fingerprint: String,
        title: String,
        format: String,
        isVideo: Bool,
        duration: Double,
        artworkFile: String?,
        dateAdded: Date
    ) throws {
        try performWrite {
            let item = MediaItem(
                id: id,
                relativePath: relativePath,
                fingerprint: fingerprint,
                title: title,
                format: format,
                isVideo: isVideo,
                duration: duration,
                position: 0,
                isPlayed: false,
                artworkFile: artworkFile,
                dateAdded: dateAdded,
                importState: .ready
            )
            modelContext.insert(item)
        }
    }

    func updateRelativePath(id: UUID, newRelativePath: String) throws {
        try performWrite {
            guard let item = try fetchItem(id: id) else { return }
            item.relativePath = newRelativePath
        }
    }

    func deleteItem(id: UUID) throws {
        try deleteItems(ids: [id])
    }

    func deleteItems(ids: [UUID]) throws {
        guard !ids.isEmpty else { return }
        try performWrite {
            var toDelete: [MediaItem] = []
            let chunkSize = 200
            var start = 0
            while start < ids.count {
                let end = min(start + chunkSize, ids.count)
                let chunk = Array(ids[start..<end])
                let predicate = #Predicate<MediaItem> { chunk.contains($0.id) }
                let items = try modelContext.fetch(FetchDescriptor<MediaItem>(predicate: predicate))
                toDelete.append(contentsOf: items)
                start = end
            }
            for item in toDelete {
                modelContext.delete(item)
            }
        }
    }

    private func fetchItem(id: UUID) throws -> MediaItem? {
        let predicate = #Predicate<MediaItem> { $0.id == id }
        var descriptor = FetchDescriptor<MediaItem>(predicate: predicate)
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }

    #if DEBUG
    func isExecutingOnMainThreadForTesting() -> Bool {
        Thread.isMainThread
    }
    #endif
}
