import Foundation

struct SystemClock: ClockProtocol {
    func now() -> Date {
        Date()
    }
}
