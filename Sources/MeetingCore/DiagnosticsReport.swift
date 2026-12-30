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

    /// Copies only rotated `meet.log*` files into `destinationDirectory`, explicitly excluding
    /// `llm-server.log` and any other files that could contain raw prompts or transcript text.
    @discardableResult
    public static func copyRedactedLogs(
        from logsDirectory: URL,
        to destinationDirectory: URL,
        fileManager: FileManager = .default
    ) throws -> Int {
        guard fileManager.fileExists(atPath: logsDirectory.path) else {
            return 0
        }
        let entries = try fileManager.contentsOfDirectory(
            at: logsDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        let allowed = entries.filter { url in
            let name = url.lastPathComponent
            guard name == "meet.log" || name.hasPrefix("meet.log.") else { return false }
            let isFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? true
            return isFile
        }
        guard !allowed.isEmpty else { return 0 }

        try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        for file in allowed {
            let target = destinationDirectory.appendingPathComponent(file.lastPathComponent)
            try? fileManager.removeItem(at: target)
            try fileManager.copyItem(at: file, to: target)
        }
        return allowed.count
    }

    /// Compresses `sourceDirectory` into a `.zip` archive off the main thread using `ProcessRunner`.
    public static func archiveDirectory(
        _ sourceDirectory: URL,
        to destinationZip: URL,
        runner: any ProcessRunning = ProcessRunner(),
        timeout: TimeInterval = 120
    ) async throws {
        let result = await runner.run(
            executable: URL(fileURLWithPath: "/usr/bin/ditto"),
            arguments: [
                "-c", "-k", "--sequesterRsrc", "--keepParent",
                sourceDirectory.path, destinationZip.path,
            ],
            environment: nil,
            timeout: timeout
        )
        guard result.succeeded else {
            let detail = result.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            throw DiagnosticsExportError.archiveFailed(
                detail.isEmpty ? "ditto exited with status \(result.exitCode)" : detail
            )
        }
    }
}

public enum DiagnosticsExportError: Error, LocalizedError, Sendable {
    case archiveFailed(String)

    public var errorDescription: String? {
        switch self {
        case .archiveFailed(let message):
            return message
        }
    }
}
