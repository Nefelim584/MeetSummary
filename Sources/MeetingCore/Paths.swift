import Foundation

public struct Paths: Sendable, Equatable {
    public let appSupport: URL
    public let recordings: URL
    public let models: URL
    public let logs: URL
    public let vault: URL

    public init(appSupport: URL, recordings: URL, models: URL, logs: URL, vault: URL) {
        self.appSupport = appSupport
        self.recordings = recordings
        self.models = models
        self.logs = logs
        self.vault = vault
    }

    public static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Paths {
        func expanded(_ raw: String) -> URL {
            URL(
                fileURLWithPath: NSString(string: raw).expandingTildeInPath,
                isDirectory: true
            )
        }

        func override(_ key: String) -> URL? {
            guard
                let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
                !raw.isEmpty
            else {
                return nil
            }
            return expanded(raw)
        }

        let appSupport = override("MEETSUM_APP_SUPPORT")
            ?? homeDirectory.appendingPathComponent(
                "Library/Application Support/MeetSummary",
                isDirectory: true
            )
        let recordings = override("MEETSUM_RECORDINGS_DIR")
            ?? appSupport.appendingPathComponent("Recordings", isDirectory: true)
        let models = override("MEETSUM_MODELS_DIR")
            ?? appSupport.appendingPathComponent("Models", isDirectory: true)
        let logs = override("MEETSUM_LOGS_DIR")
            ?? homeDirectory.appendingPathComponent("Library/Logs/MeetSummary", isDirectory: true)
        let vault = override("MEETSUM_VAULT_DIR")
            ?? homeDirectory.appendingPathComponent("Documents/Obsidian Vault", isDirectory: true)

        return Paths(
            appSupport: appSupport,
            recordings: recordings,
            models: models,
            logs: logs,
            vault: vault
        )
    }

    public func meetingDirectory(for id: UUID) -> URL {
        recordings.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// Directory containing compiled Silero VAD `.mlmodelc` bundles (`<models>/silero-vad-coreml`).
    /// Both `TranscriptionService` (via `DownloadUtils.loadModels(.vad, directory: paths.models)`)
    /// and `ModelHealth` resolve Silero VAD from this exact location, regardless of the folder
    /// name configured in `MEETSUM_MODELS_DIR`.
    public var vadModelDirectory: URL {
        models.appendingPathComponent("silero-vad-coreml", isDirectory: true)
    }
}

public struct AppConfig: Sendable, Equatable {
    public let paths: Paths
    public let llm: LLMConfig

    public init(paths: Paths, llm: LLMConfig) {
        self.paths = paths
        self.llm = llm
    }

    public static func live(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> AppConfig {
        AppConfig(
            paths: .resolve(environment: environment, homeDirectory: homeDirectory),
            llm: .live(environment: environment, homeDirectory: homeDirectory)
        )
    }
}
