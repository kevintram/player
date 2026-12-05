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
        importState: ImportState = .ready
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
        lastPlayedAt: Date? = nil,
        importState: ImportState? = nil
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
            importState: importState ?? self.importState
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

struct PlaybackPatch {
    var position: Double?
    var isPlayed: Bool?
    var lastPlayedAt: Date?

    mutating func merge(position: Double?, isPlayed: Bool?, lastPlayedAt: Date?) {
        if let position { self.position = position }
        if let isPlayed { self.isPlayed = isPlayed }
        if let lastPlayedAt { self.lastPlayedAt = lastPlayedAt }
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

    @ObservationIgnored private var persistedItems: [MediaItemRecord] = []
    @ObservationIgnored private var inFlightImports: [MediaItemRecord] = []
    @ObservationIgnored private var indexByID: [UUID: Int] = [:]
    @ObservationIgnored private var cachedAudioItems: [MediaItemRecord]?
    @ObservationIgnored private var cachedVideoItems: [MediaItemRecord]?
    @ObservationIgnored private var cachedReadyItems: [MediaItemRecord]?
    @ObservationIgnored private var cachedRecentlyPlayed: [MediaItemRecord]?
    @ObservationIgnored private var cachedSearchEntries: [(item: MediaItemRecord, normalizedTitle: String)]?
    @ObservationIgnored private var cachedSearchLocaleID: String?

    private let dataActor: LibraryDataActor
    private let fileStore: any FileStoreProtocol
    private let artworkLoader: ArtworkLoader
    private var observerToken: (any NSObjectProtocol)?
    private var highlightTasks: [UUID: Task<Void, Never>] = [:]
    private var inFlightReloadTask: Task<Void, Never>?
    private var hasPendingReload = false
    private var isReloading = false
    private var mutationVersion: UInt64 = 0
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

    private func rebuildItems(invalidateReadyCaches: Bool = true) {
        let persistedIDs = Set(persistedItems.map(\.id))
        if !inFlightImports.isEmpty {
            inFlightImports.removeAll { persistedIDs.contains($0.id) }
        }
        let merged = inFlightImports + persistedItems
        var map: [UUID: Int] = [:]
        map.reserveCapacity(merged.count)
        for (idx, item) in merged.enumerated() {
            map[item.id] = idx
        }
        indexByID = map
        if invalidateReadyCaches {
            invalidateDerivedCaches()
        } else {
            cachedAudioItems = nil
            cachedVideoItems = nil
        }
        if items != merged {
            items = merged
        }
    }

    private func invalidateDerivedCaches() {
        cachedAudioItems = nil
        cachedVideoItems = nil
        cachedReadyItems = nil
        cachedRecentlyPlayed = nil
        cachedSearchEntries = nil
    }

    var filteredItems: [MediaItemRecord] {
        // Read `items` and `filter` explicitly so @Observable tracks both dependencies.
        let allItems = items
        switch filter {
        case .all:
            return allItems
        case .audio:
            if let cached = cachedAudioItems { return cached }
            let filtered = allItems.filter { !$0.isVideo }
            cachedAudioItems = filtered
            return filtered
        case .video:
            if let cached = cachedVideoItems { return cached }
            let filtered = allItems.filter { $0.isVideo }
            cachedVideoItems = filtered
            return filtered
        }
    }

    func item(withID id: UUID) -> MediaItemRecord? {
        let allItems = items
        guard let index = indexByID[id], allItems.indices.contains(index) else { return nil }
        let candidate = allItems[index]
        guard candidate.id == id else { return nil }
        return candidate
    }

    func recentlyPlayed(limit: Int = 3) -> [MediaItemRecord] {
        guard limit > 0 else { return [] }
        let allItems = items
        let sorted: [MediaItemRecord]
        if let cached = cachedRecentlyPlayed {
            sorted = cached
        } else {
            let computed = allItems
                .filter { $0.importState == .ready && $0.lastPlayedAt != nil }
                .sorted { lhs, rhs in
                    let lhsDate = lhs.lastPlayedAt ?? .distantPast
                    let rhsDate = rhs.lastPlayedAt ?? .distantPast
                    if lhsDate != rhsDate { return lhsDate > rhsDate }
                    return lhs.dateAdded > rhs.dateAdded
                }
            cachedRecentlyPlayed = computed
            sorted = computed
        }
        return Array(sorted.prefix(limit))
    }

    func items(matching query: String) -> [MediaItemRecord] {
        PerformanceSignposts.measure(PerformanceSignposts.searchQuery) {
            let allItems = items
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                if let cached = cachedReadyItems { return cached }
                let computed = allItems.filter { $0.importState == .ready }
                cachedReadyItems = computed
                return computed
            }

            let locale = Locale.current
            let localeID = locale.identifier
            let entries: [(item: MediaItemRecord, normalizedTitle: String)]
            if let cached = cachedSearchEntries, cachedSearchLocaleID == localeID {
                entries = cached
            } else {
                let computed: [(item: MediaItemRecord, normalizedTitle: String)] = allItems.compactMap { item in
                    guard item.importState == .ready else { return nil }
                    return (item, Self.normalizeForSearch(item.title, locale: locale))
                }
                cachedSearchEntries = computed
                cachedSearchLocaleID = localeID
                entries = computed
            }

            let normalizedQuery = Self.normalizeForSearch(trimmed, locale: locale)
            return entries.compactMap { entry in
                entry.normalizedTitle.range(of: normalizedQuery, options: .literal) != nil ? entry.item : nil
            }
        }
    }

    func reload() async {
        hasPendingReload = true
        if let existing = inFlightReloadTask {
            await existing.value
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.inFlightReloadTask = nil }
            while self.hasPendingReload {
                self.hasPendingReload = false
                await self.performReloadPass()
            }
        }
        inFlightReloadTask = task
        await task.value
    }

    private func performReloadPass() async {
        await PerformanceSignposts.measureAsync(PerformanceSignposts.libraryReload) {
            isReloading = true
            patchesDuringReload.removeAll(keepingCapacity: true)
            defer {
                isReloading = false
                patchesDuringReload.removeAll(keepingCapacity: true)
            }

            let versionAtStart = mutationVersion
            await beforeReload?()
            guard var records = try? await dataActor.fetchAllLibraryRecords() else { return }
            guard versionAtStart == mutationVersion else {
                hasPendingReload = true
                return
            }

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

            if persistedItems != records {
                persistedItems = records
                rebuildItems(invalidateReadyCaches: true)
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

        mutationVersion &+= 1
        if isReloading {
            hasPendingReload = true
        }
        onItemDeleted?(id)

        highlightedIDs.remove(id)
        highlightTasks.removeValue(forKey: id)?.cancel()
        persistedItems.removeAll { $0.id == id }
        rebuildItems(invalidateReadyCaches: true)
    }

    func applyPlaceholderEvent(_ event: ImportPlaceholderEvent) {
        switch event {
        case .added(let placeholders):
            guard !placeholders.isEmpty else { return }
            let existingIDs = Set(inFlightImports.map(\.id)).union(persistedItems.map(\.id))
            let fresh = placeholders.filter { !existingIDs.contains($0.id) }
            guard !fresh.isEmpty else { return }
            inFlightImports.insert(contentsOf: fresh, at: 0)
            rebuildItems(invalidateReadyCaches: false)

        case .progress(let id, let progress):
            let clamped = progress.isFinite ? min(max(progress, 0), 1) : 0
            guard let inFlightIndex = inFlightImports.firstIndex(where: { $0.id == id }) else { return }
            let existing = inFlightImports[inFlightIndex]
            if case .importing(let currentProgress) = existing.importState, clamped <= currentProgress {
                return
            }
            let updated = existing.with(importState: .importing(clamped))
            inFlightImports[inFlightIndex] = updated
            if let itemIndex = indexByID[id], items.indices.contains(itemIndex), items[itemIndex].id == id {
                if existing.isVideo {
                    cachedVideoItems = nil
                } else {
                    cachedAudioItems = nil
                }
                items[itemIndex] = updated
            } else {
                rebuildItems(invalidateReadyCaches: false)
            }

        case .finalized(let record):
            inFlightImports.removeAll { $0.id == record.id }
            if let existingIndex = persistedItems.firstIndex(where: { $0.id == record.id }) {
                persistedItems[existingIndex] = record
            } else {
                let insertIndex = persistedItems.firstIndex { $0.dateAdded < record.dateAdded } ?? persistedItems.endIndex
                persistedItems.insert(record, at: insertIndex)
            }
            rebuildItems(invalidateReadyCaches: true)

        case .removed(let ids):
            guard !ids.isEmpty, !inFlightImports.isEmpty else { return }
            let idSet = Set(ids)
            let beforeCount = inFlightImports.count
            inFlightImports.removeAll { idSet.contains($0.id) }
            guard inFlightImports.count != beforeCount else { return }
            rebuildItems(invalidateReadyCaches: false)
        }
    }

    #if DEBUG
    var inFlightImportCountForTesting: Int {
        inFlightImports.count
    }

    var hasCachedSearchEntriesForTesting: Bool {
        cachedSearchEntries != nil
    }
    #endif

    func applyPlaybackPatch(
        id: UUID,
        position: Double? = nil,
        isPlayed: Bool? = nil,
        lastPlayedAt: Date? = nil
    ) {
        let safePosition = position.map { $0.isFinite ? max(0, $0) : 0 }
        if isReloading {
            var patch = patchesDuringReload[id] ?? PlaybackPatch()
            patch.merge(position: safePosition, isPlayed: isPlayed, lastPlayedAt: lastPlayedAt)
            patchesDuringReload[id] = patch
        }
        if let persistedIndex = persistedItems.firstIndex(where: { $0.id == id }) {
            let existing = persistedItems[persistedIndex]
            let updated = existing.with(
                position: safePosition,
                isPlayed: isPlayed,
                lastPlayedAt: lastPlayedAt
            )
            if updated != existing {
                persistedItems[persistedIndex] = updated
            }
        }
        guard let index = indexByID[id], items.indices.contains(index), items[index].id == id else { return }
        let existing = items[index]
        let updated = existing.with(
            position: safePosition,
            isPlayed: isPlayed,
            lastPlayedAt: lastPlayedAt
        )
        guard updated != existing else { return }
        invalidateDerivedCaches()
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

    private static func normalizeForSearch(_ text: String, locale: Locale = .current) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
    }
}
