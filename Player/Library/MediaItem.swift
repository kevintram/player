import Foundation
import SwiftData

enum ImportState: Equatable, Hashable, Sendable {
    case waiting
    case importing(Double)
    case ready

    var isPlayable: Bool {
        if case .ready = self { return true }
        return false
    }
}

@Model
final class MediaItem {
    #Index<MediaItem>([\.fingerprint], [\.dateAdded])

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

    @Relationship(deleteRule: .cascade, inverse: \QueueEntry.item)
    var queueEntries: [QueueEntry] = []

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
        lastPlayedAt: Date? = nil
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
    }
}
