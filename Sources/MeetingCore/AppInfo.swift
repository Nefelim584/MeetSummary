import Foundation

public enum AppInfo {
    public static let name = "MeetSummary"
    public static let fallbackVersion = "1.1.0"
    public static let fallbackBuild = "2"
    public static let bundleIdentifier = "com.nefelim584.MeetSummary"
    public static let minimumMacOS = OSVersion(major: 15, minor: 0, patch: 0)

    /// Reads `CFBundleShortVersionString` from `Bundle.main` when running as an app bundle,
    /// falling back to `fallbackVersion` for CLI binaries and test hosts.
    public static var version: String {
        version(in: .main)
    }

    /// Reads `CFBundleVersion` from `Bundle.main` when running as an app bundle,
    /// falling back to `fallbackBuild` for CLI binaries and test hosts.
    public static var build: String {
        build(in: .main)
    }

    public static func version(in bundle: Bundle) -> String {
        version(from: bundle.infoDictionary)
    }

    public static func build(in bundle: Bundle) -> String {
        build(from: bundle.infoDictionary)
    }

    public static func version(from infoDictionary: [String: Any]?) -> String {
        guard let value = (infoDictionary?["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !value.isEmpty
        else {
            return fallbackVersion
        }
        return value
    }

    public static func build(from infoDictionary: [String: Any]?) -> String {
        guard let value = (infoDictionary?["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !value.isEmpty
        else {
            return fallbackBuild
        }
        return value
    }
}
