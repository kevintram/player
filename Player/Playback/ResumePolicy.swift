import Foundation

enum ResumePolicy {
    static let periodicSaveInterval: TimeInterval = 5.0
    static let nearEndThresholdSeconds: Double = 30.0
    static let nearEndThresholdFraction: Double = 0.98

    static func isNearEnd(position: Double, duration: Double) -> Bool {
        guard position.isFinite, duration.isFinite, duration > 0 else { return false }
        let clampedPosition = min(max(position, 0), duration)
        if clampedPosition / duration >= nearEndThresholdFraction {
            return true
        }
        // Only apply the 30-second remaining rule to media longer than 30 seconds so short clips aren't immediately marked played.
        if duration > nearEndThresholdSeconds && (duration - clampedPosition) <= nearEndThresholdSeconds {
            return true
        }
        return false
    }

    static func persistedState(position: Double, duration: Double) -> (position: Double, isPlayed: Bool) {
        if isNearEnd(position: position, duration: duration) {
            return (0, true)
        }
        let safeDuration = (duration.isFinite && duration > 0) ? duration : .greatestFiniteMagnitude
        let safePosition = position.isFinite ? min(max(position, 0), safeDuration) : 0
        return (safePosition, false)
    }

    static func shouldSavePeriodically(lastSavedAt: Date?, now: Date) -> Bool {
        guard let lastSavedAt else { return true }
        return now.timeIntervalSince(lastSavedAt) >= periodicSaveInterval
    }
}
