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

    static func clampedSeconds(_ seconds: Double) -> Int {
        (seconds.isFinite && seconds > 0) ? Int(seconds.rounded(.down)) : 0
    }

    static func formatClock(_ seconds: Double) -> String {
        formatClock(clampedSeconds: clampedSeconds(seconds))
    }

    static func formatClock(clampedSeconds clamped: Int) -> String {
        let safe = max(0, clamped)
        let hours = safe / 3600
        let minutes = (safe % 3600) / 60
        let secs = safe % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    static func formatNegativeRemaining(_ seconds: Double) -> String {
        formatNegativeRemaining(clampedSeconds: clampedSeconds(seconds))
    }

    static func formatNegativeRemaining(clampedSeconds clamped: Int) -> String {
        "\u{2212}\(formatClock(clampedSeconds: clamped))"
    }

    static func formatSpeed(_ speed: Double) -> String {
        let rounded = (speed * 10).rounded() / 10
        if rounded.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(Int(rounded))×"
        }
        return String(format: "%.1f×", rounded)
    }
}
