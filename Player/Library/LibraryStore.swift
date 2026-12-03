import Foundation
import Observation
import SwiftData

struct MediaItemRecord: Identifiable, Hashable, Sendable {
    let id: UUID
    let relativePath: String
    let fingerprint: String
    let title: String
    let format: String
    let isVideo: Bool
    let duration: Double
    let position: Double
    let isPlayed: Bool
    let artworkFile: String?
    let dateAdded: Date
    let lastPlayedAt: Date?
    let importState: ImportState

    init(
        id: UUID,
        relativePath: String,
        fingerprint: String,
        title: String,
        format: String,
        isVideo: Bool,
        duration: Double,
        position: Double,
        isPlayed: Bool,
        artworkFile: String?,
        dateAdded: Date,
        lastPlayedAt: Date? = nil,
        importState: ImportState
    ) {
        self.id = id
        self.relativePath = relativePath
        self.fingerprint = fingerprint
        self.title = title
        self.format = format
        self.isVideo = isVideo
        self.duration = duration
        self.position = position
        self.isPlayed = isPlayed
        self.artworkFile = artworkFile
        self.dateAdded = dateAdded
        self.lastPlayedAt = lastPlayedAt
        self.importState = importState
    }

    func with(
        duration: Double? = nil,
        position: Double? = nil,
        isPlayed: Bool? = nil,
        lastPlayedAt: Date? = nil
    ) -> MediaItemRecord {
        MediaItemRecord(
            id: id,
            relativePath: relativePath,
            fingerprint: fingerprint,
            title: title,
            format: format,
            isVideo: isVideo,
            duration: duration ?? self.duration,
            position: position ?? self.position,
            isPlayed: isPlayed ?? self.isPlayed,
            artworkFile: artworkFile,
            dateAdded: dateAdded,
            lastPlayedAt: lastPlayedAt ?? self.lastPlayedAt,
            importState: importState
        )
    }

    var remainingDuration: Double {
        guard duration.isFinite, position.isFinite else { return 0 }
        return max(0, duration - position)
    }

    var playbackProgress: Double {
        guard duration.isFinite, position.isFinite, duration > 0 else { return 0 }
        return min(max(position / duration, 0), 1)
    }

    var subtitleText: String {
        switch importState {
        case .waiting:
            return "\(format) · Waiting"
        case .importing:
            return "\(format) · Importing"
        case .failed:
            return "\(format) · Failed"
        case .ready:
            if isPlayed {
                return "\(format) · Played"
            }
            if position > 0 && duration > 0 {
                return "\(format) · \(DurationFormatter.formatRemaining(remainingDuration))"
            }
            return "\(format) · \(DurationFormatter.formatLength(duration))"
        }
    }
}

enum LibraryFilter: Int, CaseIterable, Sendable {
    case all
    case audio
    case video

    var title: String {
        switch self {
        case .all: return "All"
        case .audio: return "Audio"
        case .video: return "Video"
        }
    }
}

@MainActor
@Observable
final class LibraryStore {
    private(set) var items: [MediaItemRecord] = []
    private(set) var hasCompletedInitialLoad: Bool = false
    var filter: LibraryFilter = .all
    private(set) var highlightedIDs: Set<UUID> = []

    var onItemDeleted: (@MainActor (UUID) -> Void)?
    var beforeReload: (@MainActor () async -> Void)?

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
    private let fileStore: any FileStoreProtocol
    private let artworkLoader: ArtworkLoader
    private var observerToken: (any NSObjectProtocol)?
    private var highlightTasks: [UUID: Task<Void, Never>] = [:]
    private var reloadGeneration: UInt64 = 0
    private var inFlightReloadTask: Task<Void, Never>?
    private var hasPendingReload = false
    private var activeReloadCount = 0
    private var patchesDuringReload: [UUID: PlaybackPatch] = [:]
    private var deletingIDs = Set<UUID>()

    init(
        dataActor: LibraryDataActor,
        fileStore: any FileStoreProtocol,
        artworkLoader: ArtworkLoader
    ) {
        self.dataActor = dataActor
        self.fileStore = fileStore
        self.artworkLoader = artworkLoader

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
        for task in highlightTasks.values {
            task.cancel()
        }
        if let observerToken {
            NotificationCenter.default.removeObserver(observerToken)
        }
    }

    var filteredItems: [MediaItemRecord] {
        switch filter {
        case .all:
            return items
        case .audio:
            return items.filter { !$0.isVideo }
        case .video:
            return items.filter { $0.isVideo }
        }
    }

    func item(withID id: UUID) -> MediaItemRecord? {
        items.first { $0.id == id }
    }

    func recentlyPlayed(limit: Int = 3) -> [MediaItemRecord] {
        guard limit > 0 else { return [] }
        return items
            .filter { $0.importState == .ready && $0.lastPlayedAt != nil }
            .sorted { lhs, rhs in
                let lhsDate = lhs.lastPlayedAt ?? .distantPast
                let rhsDate = rhs.lastPlayedAt ?? .distantPast
                if lhsDate != rhsDate { return lhsDate > rhsDate }
                return lhs.dateAdded > rhs.dateAdded
            }
            .prefix(limit)
            .map { $0 }
    }

    func items(matching query: String) -> [MediaItemRecord] {
        PerformanceSignposts.measure(PerformanceSignposts.searchQuery) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return items.filter { $0.importState == .ready }
            }
            let normalizedQuery = Self.normalizeForSearch(trimmed)
            return items.filter { item in
                guard item.importState == .ready else { return false }
                return Self.normalizeForSearch(item.title).contains(normalizedQuery)
            }
        }
    }

    func reload() async {
        if let existing = inFlightReloadTask {
            hasPendingReload = true
            await existing.value
            if hasPendingReload {
                hasPendingReload = false
                await reload()
            }
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performReloadPass()
            self.inFlightReloadTask = nil
        }
        inFlightReloadTask = task
        await task.value
    }

    private func performReloadPass() async {
        await PerformanceSignposts.measureAsync(PerformanceSignposts.libraryReload) {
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
            guard var records = try? await dataActor.fetchAllLibraryRecords() else { return }
            guard generation == reloadGeneration else { return }

            if !patchesDuringReload.isEmpty {
                for index in records.indices {
                    if let patch = patchesDuringReload[records[index].id] {
                        records[index] = records[index].with(
                            position: patch.position,
                            isPlayed: patch.isPlayed,
                            lastPlayedAt: patch.lastPlayedAt
                        )
                    }
                }
            }

            if items != records {
                items = records
            }
            if !hasCompletedInitialLoad {
                hasCompletedInitialLoad = true
            }
        }
    }

    func highlightBriefly(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        for id in ids {
            highlightedIDs.insert(id)
            highlightTasks[id]?.cancel()
            highlightTasks[id] = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2.4))
                guard !Task.isCancelled else { return }
                self?.highlightedIDs.remove(id)
                self?.highlightTasks.removeValue(forKey: id)
            }
        }
    }

    func deleteItem(id: UUID) async {
        guard !deletingIDs.contains(id),
              let item = item(withID: id),
              item.importState == .ready else { return }
        deletingIDs.insert(id)
        defer { deletingIDs.remove(id) }

        if let artworkFile = item.artworkFile {
            artworkLoader.evict(filename: artworkFile)
        }

        // Remove disk files off the main actor before deleting the DB row so a concurrent
        // LibrarySync can never observe the file on disk without a row and resurrect it.
        let relativePath = item.relativePath
        let artworkFile = item.artworkFile
        let store = fileStore
        await Task.detached(priority: .userInitiated) {
            if !relativePath.isEmpty {
                try? store.deleteFile(atRelativePath: relativePath)
            }
            if let artworkFile {
                try? store.deleteArtwork(filename: artworkFile)
            }
        }.value

        do {
            try await dataActor.deleteItem(id: id)
        } catch {
            return
        }

        reloadGeneration &+= 1
        onItemDeleted?(id)

        highlightedIDs.remove(id)
        highlightTasks.removeValue(forKey: id)?.cancel()
        items.removeAll { $0.id == id }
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
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let existing = items[index]
        let updated = existing.with(
            position: safePosition,
            isPlayed: isPlayed,
            lastPlayedAt: lastPlayedAt
        )
        guard updated != existing else { return }
        items[index] = updated
    }

    func setPlayed(_ isPlayed: Bool, for id: UUID) async {
        do {
            try await dataActor.updatePlaybackProgress(id: id, position: 0, isPlayed: isPlayed)
        } catch {
            return
        }
        applyPlaybackPatch(id: id, position: 0, isPlayed: isPlayed)
    }

    private static func normalizeForSearch(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}
