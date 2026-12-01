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
}
