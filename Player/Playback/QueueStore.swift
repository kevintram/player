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
    private(set) var entries: [QueueItemRecord] = []

    private let dataActor: LibraryDataActor
    private var observerToken: (any NSObjectProtocol)?
    private var reloadGeneration: UInt64 = 0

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
        guard let fetched = try? await dataActor.fetchQueueRecords() else { return }
        guard generation == reloadGeneration else { return }
        if entries != fetched {
            entries = fetched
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
