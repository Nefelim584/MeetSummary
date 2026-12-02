import Foundation

/// Redacted support bundle metadata. It intentionally excludes transcript
/// text, audio, the Notion token, and the meeting database.
public struct DiagnosticsReport: Encodable, Sendable {
    public static let currentSchemaVersion = 1

    public struct PathsSnapshot: Encodable, Sendable {
        public var appSupport: String
        public var recordings: String
        public var models: String
        public var logs: String
        public var vault: String

        public init(appSupport: String, recordings: String, models: String, logs: String, vault: String) {
            self.appSupport = appSupport
            self.recordings = recordings
            self.models = models
            self.logs = logs
            self.vault = vault
        }
    }

    public struct ModelPresence: Encodable, Sendable {
        public var parakeet: Bool
        public var diarization: Bool
        public var vad: Bool

        public init(parakeet: Bool, diarization: Bool, vad: Bool) {
            self.parakeet = parakeet
            self.diarization = diarization
            self.vad = vad
        }
    }

    public var schemaVersion: Int
    public var generatedAt: Date
    public var appVersion: String
    public var appBuild: String
    public var macOSVersion: String
    public var architecture: String
    public var physicalMemoryBytes: UInt64
    public var freeDiskBytes: Int64?
    public var meetingCount: Int
    public var modelPresence: ModelPresence
    public var settings: AppSettingsSnapshot?
    public var paths: PathsSnapshot
    public var notes: [String]

    public init(
        schemaVersion: Int = DiagnosticsReport.currentSchemaVersion,
        generatedAt: Date = Date(),
        appVersion: String = AppInfo.version,
        appBuild: String = AppInfo.build,
        macOSVersion: String,
        architecture: String,
        physicalMemoryBytes: UInt64,
        freeDiskBytes: Int64?,
        meetingCount: Int,
        modelPresence: ModelPresence,
        settings: AppSettingsSnapshot?,
        paths: PathsSnapshot,
        notes: [String] = [
            "Logs may contain meeting titles and file paths; transcript text is redacted.",
            "The Notion integration token is stored in the Keychain and is not included.",
            "Meeting audio and the library database are not included.",
            "System crash reports for MeetSummary are included when present.",
        ]
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.macOSVersion = macOSVersion
        self.architecture = architecture
        self.physicalMemoryBytes = physicalMemoryBytes
        self.freeDiskBytes = freeDiskBytes
        self.meetingCount = meetingCount
        self.modelPresence = modelPresence
        self.settings = settings
        self.paths = paths
        self.notes = notes
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
}
