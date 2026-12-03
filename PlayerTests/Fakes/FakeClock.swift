import Foundation
import Synchronization
@testable import Player

final class FakeClock: ClockProtocol, Sendable {
    private let current: Mutex<Date>

    init(now: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.current = Mutex(now)
    }

    func now() -> Date {
        current.withLock { $0 }
    }

    func set(_ date: Date) {
        current.withLock { $0 = date }
    }

    func advance(by interval: TimeInterval) {
        current.withLock { $0 = $0.addingTimeInterval(interval) }
    }
}
