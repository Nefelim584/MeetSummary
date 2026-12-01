import Foundation

public struct VersionInfo: Codable, Sendable, Equatable {
    public let name: String
    public let version: String
    public let build: String
    public let bundleIdentifier: String
    public let minimumSystemVersion: String

    public init(
        name: String,
        version: String,
        build: String,
        bundleIdentifier: String,
        minimumSystemVersion: String
    ) {
        self.name = name
        self.version = version
        self.build = build
        self.bundleIdentifier = bundleIdentifier
        self.minimumSystemVersion = minimumSystemVersion
    }

    public static var current: VersionInfo {
        VersionInfo(
            name: AppInfo.name,
            version: AppInfo.version,
            build: AppInfo.build,
            bundleIdentifier: AppInfo.bundleIdentifier,
            minimumSystemVersion: AppInfo.minimumMacOS.description
        )
    }
}
