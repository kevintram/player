import Foundation
import SwiftData

@Model
final class QueueEntry {
    @Attribute(.unique) var id: UUID
    var item: MediaItem?
    var sortIndex: Int

    init(id: UUID = UUID(), item: MediaItem, sortIndex: Int) {
        self.id = id
        self.item = item
        self.sortIndex = sortIndex
    }
}
