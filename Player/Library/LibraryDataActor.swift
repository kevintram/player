import Foundation
import SwiftData

struct MediaItemSyncSnapshot: Sendable {
    let id: UUID
    let relativePath: String
    let fingerprint: String
    let artworkFile: String?
    let importState: ImportState
}

/// Serialized off-main-actor SwiftData writer/reader using a fresh `ModelContext`
/// per operation so cross-context stale objects can never accumulate.
actor LibraryDataActor {
    private let modelContainer: ModelContainer

    init(modelContainer: ModelContainer) {
        self.modelContainer = modelContainer
    }

    private func makeContext() -> ModelContext {
        let context = ModelContext(modelContainer)
        context.autosaveEnabled = false
        return context
    }

    func existingFingerprints() throws -> Set<String> {
        let context = makeContext()
        let items = try context.fetch(FetchDescriptor<MediaItem>())
        var result = Set<String>()
        for item in items where !item.fingerprint.isEmpty && item.importState == .ready {
            result.insert(item.fingerprint)
        }
        return result
    }

    func allItemSnapshots() throws -> [MediaItemSyncSnapshot] {
        let context = makeContext()
        let items = try context.fetch(FetchDescriptor<MediaItem>())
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
        let context = makeContext()
        let descriptor = FetchDescriptor<MediaItem>(
            sortBy: [SortDescriptor(\MediaItem.dateAdded, order: .reverse)]
        )
        let items = try context.fetch(descriptor)
        return items.map { item in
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
                importState: item.importState
            )
        }
    }

    func updatePlaybackProgress(id: UUID, position: Double, isPlayed: Bool) throws {
        let context = makeContext()
        guard let item = try fetchItem(id: id, in: context) else { return }
        item.position = position.isFinite ? max(0, position) : 0
        item.isPlayed = isPlayed
        try context.save()
    }

    func insertPlaceholder(
        id: UUID,
        relativePath: String,
        fingerprint: String,
        title: String,
        format: String,
        isVideo: Bool,
        dateAdded: Date,
        importState: ImportState
    ) throws {
        let context = makeContext()
        let item = MediaItem(
            id: id,
            relativePath: relativePath,
            fingerprint: fingerprint,
            title: title,
            format: format,
            isVideo: isVideo,
            duration: 0,
            position: 0,
            isPlayed: false,
            artworkFile: nil,
            dateAdded: dateAdded,
            importState: importState
        )
        context.insert(item)
        try context.save()
    }

    func updateImportState(id: UUID, state: ImportState) throws {
        let context = makeContext()
        guard let item = try fetchItem(id: id, in: context) else { return }
        if case .importing(let nextProgress) = state {
            if item.importState == .ready {
                return
            }
            if case .importing(let currentProgress) = item.importState, nextProgress < currentProgress {
                return
            }
        }
        item.importState = state
        try context.save()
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
        let context = makeContext()
        guard let item = try fetchItem(id: id, in: context) else { return }
        item.relativePath = relativePath
        item.fingerprint = fingerprint
        item.title = title
        item.isVideo = isVideo
        item.duration = duration.isFinite ? max(0, duration) : 0
        item.artworkFile = artworkFile
        item.importState = .ready
        try context.save()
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
        let context = makeContext()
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
        context.insert(item)
        try context.save()
    }

    func updateRelativePath(id: UUID, newRelativePath: String) throws {
        let context = makeContext()
        guard let item = try fetchItem(id: id, in: context) else { return }
        item.relativePath = newRelativePath
        try context.save()
    }

    func deleteItem(id: UUID) throws {
        let context = makeContext()
        guard let item = try fetchItem(id: id, in: context) else { return }
        context.delete(item)
        try context.save()
    }

    func deleteItems(ids: [UUID]) throws {
        guard !ids.isEmpty else { return }
        let context = makeContext()
        for id in ids {
            if let item = try fetchItem(id: id, in: context) {
                context.delete(item)
            }
        }
        try context.save()
    }

    private func fetchItem(id: UUID, in context: ModelContext) throws -> MediaItem? {
        let predicate = #Predicate<MediaItem> { $0.id == id }
        var descriptor = FetchDescriptor<MediaItem>(predicate: predicate)
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }
}
