import Foundation

@MainActor
final class SettingsStore {
    private enum Keys {
        static let playbackSpeed = "player.playbackSpeed"
        static let nowPlayingItemID = "player.nowPlayingItemID"
    }

    static let minSpeed: Double = 0.5
    static let maxSpeed: Double = 3.0
    static let defaultSpeed: Double = 1.0

    private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }

    var playbackSpeed: Double {
        get {
            guard userDefaults.object(forKey: Keys.playbackSpeed) != nil else {
                return Self.defaultSpeed
            }
            return Self.clampSpeed(userDefaults.double(forKey: Keys.playbackSpeed))
        }
        set {
            userDefaults.set(Self.clampSpeed(newValue), forKey: Keys.playbackSpeed)
        }
    }

    var nowPlayingItemID: UUID? {
        get {
            guard let raw = userDefaults.string(forKey: Keys.nowPlayingItemID) else {
                return nil
            }
            return UUID(uuidString: raw)
        }
        set {
            if let newValue {
                userDefaults.set(newValue.uuidString, forKey: Keys.nowPlayingItemID)
            } else {
                userDefaults.removeObject(forKey: Keys.nowPlayingItemID)
            }
        }
    }

    static func clampSpeed(_ speed: Double) -> Double {
        guard speed.isFinite else { return defaultSpeed }
        let clamped = min(max(speed, minSpeed), maxSpeed)
        return (clamped * 10).rounded() / 10
    }
}
