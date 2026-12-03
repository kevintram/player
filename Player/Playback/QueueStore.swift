import Foundation
import Observation

struct QueueItemRecord: Identifiable, Hashable, Sendable {
    let entryID: UUID
    let sortIndex: Int
    let item: MediaItemRecord

    var id: UUID { entryID }
}

@MainActor
@Observable
final class QueueStore {
    private(set) var entries: [QueueItemRecord] = [] {
        didSet {
            rebuildIndex()
        }
    }
    var beforeReload: (@MainActor () async -> Void)?

    @ObservationIgnored private var entryIndexByID: [UUID: Int] = [:]

    private func rebuildIndex() {
        let current = entries
        var map: [UUID: Int] = [:]
        map.reserveCapacity(current.count)
        for (idx, entry) in current.enumerated() {
            map[entry.entryID] = idx
        }
        entryIndexByID = map
    }

    func entry(withID entryID: UUID) -> QueueItemRecord? {
        let all = entries
        guard let idx = entryIndexByID[entryID], all.indices.contains(idx) else { return nil }
        let candidate = all[idx]
        guard candidate.entryID == entryID else { return nil }
        return candidate
    }

    private struct PlaybackPatch {
        var position: Double?
        var isPlayed: Bool?
        var lastPlayedAt: Date?

        mutating func merge(position: Double?, isPlayed: Bool?, lastPlayedAt: Date?) {
            if let position { self.position = position }
            if let isPlayed { self.isPlayed = isPlayed }
            if let lastPlayedAt { self.lastPlayedAt = lastPlayedAt }
        }
    }

    private let dataActor: LibraryDataActor
    private var observerToken: (any NSObjectProtocol)?
    private var reloadGeneration: UInt64 = 0
    private var activeReloadCount = 0
    private var patchesDuringReload: [UUID: PlaybackPatch] = [:]

    init(dataActor: LibraryDataActor) {
        self.dataActor = dataActor
        observerToken = NotificationCenter.default.addObserver(
            forName: .libraryDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.reload()
            }
        }
    }

    isolated deinit {
        if let observerToken {
            NotificationCenter.default.removeObserver(observerToken)
        }
    }

    func reload() async {
        reloadGeneration &+= 1
        let generation = reloadGeneration
        activeReloadCount += 1
        if activeReloadCount == 1 {
            patchesDuringReload.removeAll(keepingCapacity: true)
        }
        defer {
            activeReloadCount -= 1
            if activeReloadCount == 0 {
                patchesDuringReload.removeAll(keepingCapacity: true)
            }
        }

        await beforeReload?()
        guard generation == reloadGeneration else { return }
        guard var fetched = try? await dataActor.fetchQueueRecords() else { return }
        guard generation == reloadGeneration else { return }

        if !patchesDuringReload.isEmpty {
            for index in fetched.indices {
                if let patch = patchesDuringReload[fetched[index].item.id] {
                    let entry = fetched[index]
                    fetched[index] = QueueItemRecord(
                        entryID: entry.entryID,
                        sortIndex: entry.sortIndex,
                        item: entry.item.with(
                            position: patch.position,
                            isPlayed: patch.isPlayed,
                            lastPlayedAt: patch.lastPlayedAt
                        )
                    )
                }
            }
        }

        if entries != fetched {
            entries = fetched
        }
    }

    func applyPlaybackPatch(
        id: UUID,
        position: Double? = nil,
        isPlayed: Bool? = nil,
        lastPlayedAt: Date? = nil
    ) {
        let safePosition = position.map { $0.isFinite ? max(0, $0) : 0 }
        if activeReloadCount > 0 {
            var patch = patchesDuringReload[id] ?? PlaybackPatch()
            patch.merge(position: safePosition, isPlayed: isPlayed, lastPlayedAt: lastPlayedAt)
            patchesDuringReload[id] = patch
        }
        var changed = false
        var updatedEntries = entries
        for index in updatedEntries.indices where updatedEntries[index].item.id == id {
            let entry = updatedEntries[index]
            let updatedItem = entry.item.with(
                position: safePosition,
                isPlayed: isPlayed,
                lastPlayedAt: lastPlayedAt
            )
            if updatedItem != entry.item {
                updatedEntries[index] = QueueItemRecord(
                    entryID: entry.entryID,
                    sortIndex: entry.sortIndex,
                    item: updatedItem
                )
                changed = true
            }
        }
        if changed {
            entries = updatedEntries
        }
    }

    func playNext(itemID: UUID) async {
        reloadGeneration &+= 1
        try? await dataActor.playNext(itemID: itemID)
        await reload()
    }

    func playLast(itemID: UUID) async {
        reloadGeneration &+= 1
        try? await dataActor.playLast(itemID: itemID)
        await reload()
    }

    func remove(entryID: UUID) async {
        reloadGeneration &+= 1
        entries.removeAll { $0.entryID == entryID }
        try? await dataActor.removeQueueEntry(entryID: entryID)
        await reload()
    }

    func reorder(entryIDs: [UUID]) async {
        reloadGeneration &+= 1
        let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.entryID, $0) })
        entries = entryIDs.enumerated().compactMap { idx, id in
            guard let existing = byID[id] else { return nil }
            return QueueItemRecord(entryID: existing.entryID, sortIndex: idx, item: existing.item)
        }
        try? await dataActor.reorderQueue(entryIDs: entryIDs)
        await reload()
    }

    func move(from sourceIndex: Int, to destinationIndex: Int) async {
        guard entries.indices.contains(sourceIndex),
              destinationIndex >= 0,
              destinationIndex < entries.count,
              sourceIndex != destinationIndex else {
            return
        }
        var updatedIDs = entries.map(\.entryID)
        let moved = updatedIDs.remove(at: sourceIndex)
        updatedIDs.insert(moved, at: destinationIndex)
        await reorder(entryIDs: updatedIDs)
    }

    func clear() async {
        reloadGeneration &+= 1
        entries.removeAll()
        try? await dataActor.clearQueue()
        await reload()
    }

    func popNext() async -> MediaItemRecord? {
        reloadGeneration &+= 1
        let next = try? await dataActor.popNextQueueItem()
        await reload()
        return next
    }
}
