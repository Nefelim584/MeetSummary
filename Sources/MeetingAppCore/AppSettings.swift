import Foundation
import MeetingCore
import Observation

@MainActor
@Observable
public final class AppSettings {
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let baseLLM: LLMConfig

    public var vaultPath: String {
        didSet { defaults.set(vaultPath, forKey: Keys.vaultPath) }
    }
    public var llmPort: Int {
        didSet { defaults.set(llmPort, forKey: Keys.llmPort) }
    }
    public var llmContext: Int {
        didSet { defaults.set(llmContext, forKey: Keys.llmContext) }
    }
    public var autoStartLLM: Bool {
        didSet { defaults.set(autoStartLLM, forKey: Keys.autoStartLLM) }
    }
    public var deleteAudioAfterExport: Bool {
        didSet { defaults.set(deleteAudioAfterExport, forKey: Keys.deleteAudioAfterExport) }
    }
    public var deleteAudioAfterTranscription: Bool {
        didSet {
            defaults.set(
                deleteAudioAfterTranscription,
                forKey: Keys.deleteAudioAfterTranscription
            )
        }
    }
    public var notionParentPageID: String {
        didSet { defaults.set(notionParentPageID, forKey: Keys.notionParentPageID) }
    }
    public var notionCloudExportEnabled: Bool {
        didSet {
            defaults.set(notionCloudExportEnabled, forKey: Keys.notionCloudExportEnabled)
        }
    }
    public var liveCaptionsEnabled: Bool {
        didSet { defaults.set(liveCaptionsEnabled, forKey: Keys.liveCaptionsEnabled) }
    }
    public var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Keys.onboarding) }
    }

    public init(
        defaults: UserDefaults = .standard,
        baseLLM: LLMConfig = AppConfig.live().llm,
        defaultVaultPath: String? = nil
    ) {
        self.defaults = defaults
        self.baseLLM = baseLLM
        let defaultVault = defaultVaultPath ?? AppConfig.live().paths.vault.path
        vaultPath = defaults.string(forKey: Keys.vaultPath) ?? defaultVault
        llmPort = defaults.object(forKey: Keys.llmPort) as? Int ?? baseLLM.port
        llmContext = defaults.object(forKey: Keys.llmContext) as? Int ?? baseLLM.contextSize
        autoStartLLM = defaults.object(forKey: Keys.autoStartLLM) as? Bool ?? true
        deleteAudioAfterExport = defaults.object(forKey: Keys.deleteAudioAfterExport) as? Bool ?? false
        deleteAudioAfterTranscription = defaults.object(
            forKey: Keys.deleteAudioAfterTranscription
        ) as? Bool ?? false
        notionParentPageID = defaults.string(forKey: Keys.notionParentPageID) ?? ""
        notionCloudExportEnabled = defaults.object(
            forKey: Keys.notionCloudExportEnabled
        ) as? Bool ?? false
        liveCaptionsEnabled = defaults.object(forKey: Keys.liveCaptionsEnabled) as? Bool ?? false
        hasCompletedOnboarding = defaults.bool(forKey: Keys.onboarding)
    }

    public var vaultURL: URL {
        URL(
            fileURLWithPath: NSString(string: vaultPath).expandingTildeInPath,
            isDirectory: true
        )
    }

    public var snapshot: AppSettingsSnapshot {
        AppSettingsSnapshot(
            vaultPath: vaultPath,
            llmPort: llmPort,
            llmContext: llmContext,
            autoStartLLM: autoStartLLM,
            deleteAudioAfterExport: deleteAudioAfterExport,
            deleteAudioAfterTranscription: deleteAudioAfterTranscription,
            asrEngine: AppSettingsSnapshot.defaultASREngine,
            languageHint: AppSettingsSnapshot.defaultLanguageHint,
            liveCaptionsEnabled: liveCaptionsEnabled,
            notionParentPageID: notionParentPageID,
            notionCloudExportEnabled: notionCloudExportEnabled
        )
    }

    public func apply(_ snapshot: AppSettingsSnapshot) {
        let value = snapshot.validated()
        vaultPath = value.vaultPath
        llmPort = value.llmPort
        llmContext = value.llmContext
        autoStartLLM = value.autoStartLLM
        deleteAudioAfterExport = value.deleteAudioAfterExport
        deleteAudioAfterTranscription = value.deleteAudioAfterTranscription
        liveCaptionsEnabled = value.liveCaptionsEnabled
        notionParentPageID = value.notionParentPageID
        notionCloudExportEnabled = value.notionCloudExportEnabled
    }

    public func llmConfig(base: LLMConfig) -> LLMConfig {
        LLMConfig(
            executable: base.executable,
            preset: base.preset,
            host: base.host,
            port: min(max(1, llmPort), 65_535),
            contextSize: min(max(2_048, llmContext), 65_536),
            gpuLayers: base.gpuLayers,
            threads: base.threads,
            modelPath: base.modelPath
        )
    }

    private enum Keys {
        static let vaultPath = "settings.vaultPath"
        static let llmPort = "settings.llmPort"
        static let llmContext = "settings.llmContext"
        static let autoStartLLM = "settings.autoStartLLM"
        static let deleteAudioAfterExport = "settings.deleteAudioAfterExport"
        static let deleteAudioAfterTranscription = "settings.deleteAudioAfterTranscription"
        static let notionParentPageID = "settings.notionParentPageID"
        static let notionCloudExportEnabled = "settings.notionCloudExportEnabled"
        static let liveCaptionsEnabled = "settings.liveCaptionsEnabled"
        static let onboarding = "settings.hasCompletedOnboarding"
    }
}
