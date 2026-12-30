import Foundation

/// Portable, non-secret app settings. The Notion integration token is stored
/// separately in the Keychain and is deliberately absent here.
public struct AppSettingsSnapshot: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 2
    public static let defaultASREngine = "parakeet-tdt-0.6b-v3"
    public static let defaultLanguageHint = "auto"

    public var schemaVersion: Int
    public var vaultPath: String
    public var llmPort: Int
    public var llmContext: Int
    public var autoStartLLM: Bool
    public var deleteAudioAfterExport: Bool
    // v1's false was the default, not consent to keep recordings.
    public var audioRetention: AudioRetentionPolicy?
    public var asrEngine: String
    public var languageHint: String
    public var liveCaptionsEnabled: Bool
    public var notionParentPageID: String
    public var notionCloudExportEnabled: Bool

    public init(
        schemaVersion: Int = AppSettingsSnapshot.currentSchemaVersion,
        vaultPath: String,
        llmPort: Int,
        llmContext: Int,
        autoStartLLM: Bool,
        deleteAudioAfterExport: Bool,
        audioRetention: AudioRetentionPolicy = .ephemeral,
        asrEngine: String,
        languageHint: String,
        liveCaptionsEnabled: Bool,
        notionParentPageID: String,
        notionCloudExportEnabled: Bool
    ) {
        self.schemaVersion = schemaVersion
        self.vaultPath = vaultPath
        self.llmPort = llmPort
        self.llmContext = llmContext
        self.autoStartLLM = autoStartLLM
        self.deleteAudioAfterExport = deleteAudioAfterExport
        self.audioRetention = audioRetention
        self.asrEngine = asrEngine
        self.languageHint = languageHint
        self.liveCaptionsEnabled = liveCaptionsEnabled
        self.notionParentPageID = notionParentPageID
        self.notionCloudExportEnabled = notionCloudExportEnabled
    }

    public func validated() -> AppSettingsSnapshot {
        var copy = self
        copy.schemaVersion = Self.currentSchemaVersion
        copy.audioRetention = audioRetention?.validated ?? .ephemeral
        copy.vaultPath = vaultPath.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.llmPort = min(max(1_024, llmPort), 65_535)
        copy.llmContext = min(max(2_048, llmContext), 65_536)
        copy.asrEngine = asrEngine.isEmpty ? Self.defaultASREngine : asrEngine
        copy.languageHint = languageHint.isEmpty ? Self.defaultLanguageHint : languageHint
        copy.notionParentPageID = notionParentPageID
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return copy
    }

    public static func decode(_ data: Data) throws -> AppSettingsSnapshot {
        do {
            let snapshot = try JSONDecoder().decode(AppSettingsSnapshot.self, from: data)
            guard snapshot.schemaVersion <= currentSchemaVersion else {
                throw AppSettingsSnapshotError.unsupportedVersion(snapshot.schemaVersion)
            }
            return snapshot.validated()
        } catch let error as AppSettingsSnapshotError {
            throw error
        } catch {
            throw AppSettingsSnapshotError.decodeFailed(error.localizedDescription)
        }
    }

    public func encoded() throws -> Data {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            return try encoder.encode(validated())
        } catch {
            throw AppSettingsSnapshotError.encodeFailed(error.localizedDescription)
        }
    }
}

public enum AppSettingsSnapshotError: Error, LocalizedError, Sendable {
    case decodeFailed(String)
    case encodeFailed(String)
    case unsupportedVersion(Int)

    public var errorDescription: String? {
        switch self {
        case .decodeFailed(let message):
            return "Could not read settings JSON: \(message)"
        case .encodeFailed(let message):
            return "Could not write settings JSON: \(message)"
        case .unsupportedVersion(let version):
            return "Settings schema version \(version) is newer than this app supports."
        }
    }
}
