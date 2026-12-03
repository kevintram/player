import Foundation

enum DurationFormatter {
    static func formatLength(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0m" }
        let totalMinutes = Int((seconds / 60).rounded(.down))
        if totalMinutes < 1 {
            return "< 1m"
        }
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        return "\(minutes)m"
    }

    static func formatRemaining(_ seconds: Double) -> String {
        "\(formatLength(seconds)) left"
    }

    static func formatClock(_ seconds: Double) -> String {
        let clamped = (seconds.isFinite && seconds > 0) ? Int(seconds.rounded(.down)) : 0
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let secs = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    static func formatNegativeRemaining(_ seconds: Double) -> String {
        "\u{2212}\(formatClock(seconds))"
    }

    static func formatSpeed(_ speed: Double) -> String {
        let rounded = (speed * 10).rounded() / 10
        if rounded.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(Int(rounded))×"
        }
        return String(format: "%.1f×", rounded)
    }
}
