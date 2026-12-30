import Foundation

public enum Format {
    public static func bytes(_ bytes: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var unit = 0
        while abs(value) >= 1000, unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        if unit == 0 {
            return "\(Int(value)) B"
        }
        return String(format: "%.1f %@", value, units[unit])
    }

    public static func gibibytes(_ bytes: UInt64) -> String {
        String(format: "%.1f GiB", Double(bytes) / 1_073_741_824.0)
    }

    public static func seconds(_ value: Double) -> String {
        String(format: "%.1fs", value)
    }

    /// Formats a timeline position as `HH:MM:SS` (floored, clamped to `>= 0`).
    public static func timestamp(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02d:%02d:%02d", total / 3_600, (total % 3_600) / 60, total % 60)
    }

    /// Formats a meeting or track duration as `MM:SS`, expanding to `HH:MM:SS` at or above 1 hour
    /// (rounded to the nearest second, clamped to `>= 0`).
    public static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total >= 3_600 {
            return String(format: "%02d:%02d:%02d", total / 3_600, (total % 3_600) / 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    /// Formats an elapsed timer or live caption offset as `MM:SS`, expanding to `HH:MM:SS`
    /// at or above 1 hour (floored, clamped to `>= 0`).
    public static func elapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        if total >= 3_600 {
            return String(format: "%02d:%02d:%02d", total / 3_600, (total % 3_600) / 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
