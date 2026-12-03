import Foundation
import SwiftData

enum ImportState: Equatable, Hashable, Sendable {
    case waiting
    case importing(Double)
    case ready
    case failed(String)

    var isPlayable: Bool {
        if case .ready = self { return true }
        return false
    }
}

@Model
final class MediaItem {
    #Index<MediaItem>([\.fingerprint, \.importStatusRaw], [\.dateAdded])

    static let readyStatusRaw = "ready"

    @Attribute(.unique) var id: UUID
    var relativePath: String
    var fingerprint: String
    var title: String
    var format: String
    var isVideo: Bool
    var duration: Double
    var position: Double
    var isPlayed: Bool
    var artworkFile: String?
    var dateAdded: Date
    var lastPlayedAt: Date?

    // Persisted primitives backing `importState` so SwiftData predicates and migrations remain simple.
    var importStatusRaw: String
    var importProgress: Double
    var importErrorMessage: String?

    @Relationship(deleteRule: .cascade, inverse: \QueueEntry.item)
    var queueEntries: [QueueEntry] = []

    var importState: ImportState {
        get {
            switch importStatusRaw {
            case "waiting":
                return .waiting
            case "importing":
                let safe = importProgress.isFinite ? min(max(importProgress, 0), 1) : 0
                return .importing(safe)
            case "failed":
                return .failed(importErrorMessage ?? "Import failed.")
            default:
                return .ready
            }
        }
        set {
            switch newValue {
            case .waiting:
                importStatusRaw = "waiting"
                importProgress = 0
                importErrorMessage = nil
            case .importing(let progress):
                importStatusRaw = "importing"
                importProgress = progress.isFinite ? min(max(progress, 0), 1) : 0
                importErrorMessage = nil
            case .ready:
                importStatusRaw = "ready"
                importProgress = 1
                importErrorMessage = nil
            case .failed(let message):
                importStatusRaw = "failed"
                importProgress = 0
                importErrorMessage = message
            }
        }
    }

    var remainingDuration: Double {
        guard duration.isFinite, position.isFinite else { return 0 }
        return max(0, duration - position)
    }

    var playbackProgress: Double {
        guard duration.isFinite, position.isFinite, duration > 0 else { return 0 }
        return min(max(position / duration, 0), 1)
    }

    init(
        id: UUID = UUID(),
        relativePath: String,
        fingerprint: String,
        title: String,
        format: String,
        isVideo: Bool,
        duration: Double = 0,
        position: Double = 0,
        isPlayed: Bool = false,
        artworkFile: String? = nil,
        dateAdded: Date = Date(),
        lastPlayedAt: Date? = nil,
        importState: ImportState = .ready
    ) {
        self.id = id
        self.relativePath = relativePath
        self.fingerprint = fingerprint
        self.title = title
        self.format = format
        self.isVideo = isVideo
        self.duration = duration.isFinite ? max(0, duration) : 0
        self.position = position.isFinite ? max(0, position) : 0
        self.isPlayed = isPlayed
        self.artworkFile = artworkFile
        self.dateAdded = dateAdded
        self.lastPlayedAt = lastPlayedAt
        self.importStatusRaw = "ready"
        self.importProgress = 1
        self.importErrorMessage = nil
        self.importState = importState
    }
}
