import Foundation

public struct OSVersion: Sendable, Equatable, Comparable, Codable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public static func < (lhs: OSVersion, rhs: OSVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    public var description: String {
        "\(major).\(minor).\(patch)"
    }
}

public struct SystemInfo: Sendable, Equatable {
    public let osVersion: OSVersion
    public let architecture: String
    public let physicalMemoryBytes: UInt64
    public let freeDiskBytes: Int64?
    public let xcodeAppURL: URL?

    public init(
        osVersion: OSVersion,
        architecture: String,
        physicalMemoryBytes: UInt64,
        freeDiskBytes: Int64?,
        xcodeAppURL: URL?
    ) {
        self.osVersion = osVersion
        self.architecture = architecture
        self.physicalMemoryBytes = physicalMemoryBytes
        self.freeDiskBytes = freeDiskBytes
        self.xcodeAppURL = xcodeAppURL
    }

    public static func current(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> SystemInfo {
        let version = ProcessInfo.processInfo.operatingSystemVersion

        #if arch(arm64)
        let architecture = "arm64"
        #elseif arch(x86_64)
        let architecture = "x86_64"
        #else
        let architecture = "unknown"
        #endif

        let freeDiskBytes = (try? homeDirectory.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        ))?.volumeAvailableCapacityForImportantUsage

        return SystemInfo(
            osVersion: OSVersion(
                major: version.majorVersion,
                minor: version.minorVersion,
                patch: version.patchVersion
            ),
            architecture: architecture,
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
            freeDiskBytes: freeDiskBytes,
            xcodeAppURL: locateXcode(homeDirectory: homeDirectory)
        )
    }

    private static func locateXcode(homeDirectory: URL) -> URL? {
        let candidates = [
            URL(fileURLWithPath: "/Applications/Xcode.app", isDirectory: true),
            URL(fileURLWithPath: "/Applications/Xcode-beta.app", isDirectory: true),
            homeDirectory.appendingPathComponent("Applications/Xcode.app", isDirectory: true),
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
