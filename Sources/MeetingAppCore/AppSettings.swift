import Foundation
import MeetingCore
import Observation

@MainActor
@Observable
public final class AppSettings {
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let baseLLM: LLMConfig

    // Machine-specific endpoints are not imported from portable settings or included in diagnostics.
    public private(set) var provider = LLMProviderProfile()

    public func savedProvider(_ kind: LLMProviderKind) -> LLMProviderProfile? {
        guard let data = defaults.data(forKey: Keys.provider + "." + kind.rawValue),
              let stored = try? JSONDecoder().decode(LLMProviderProfile.self, from: data),
              stored.kind == kind else { return nil }
        return try? stored.validated()
    }

    public func activateProvider(_ profile: LLMProviderProfile) throws {
        let value = try profile.validated()
        defaults.set(try JSONEncoder().encode(value), forKey: Keys.provider + "." + value.kind.rawValue)
        defaults.set(value.kind.rawValue, forKey: Keys.provider)
        provider = value
    }

    public var privacyDescription: String {
        let summary = provider.isRemote
            ? "Remote summaries send text to \(provider.host) after confirmation."
            : "Summary endpoint: local."
        let notion = notionCloudExportEnabled ? " Notion text export enabled." : ""
        return "Audio stays on this Mac. " + summary + notion
    }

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
    public var audioRetention: AudioRetentionPolicy {
        didSet {
            defaults.set(try? JSONEncoder().encode(audioRetention), forKey: Keys.audioRetention)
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
        audioRetention = defaults.data(forKey: Keys.audioRetention)
            .flatMap { try? JSONDecoder().decode(AudioRetentionPolicy.self, from: $0) }?
            .validated ?? .ephemeral
        notionParentPageID = defaults.string(forKey: Keys.notionParentPageID) ?? ""
        notionCloudExportEnabled = defaults.object(
            forKey: Keys.notionCloudExportEnabled
        ) as? Bool ?? false
        liveCaptionsEnabled = defaults.object(forKey: Keys.liveCaptionsEnabled) as? Bool ?? false
        hasCompletedOnboarding = defaults.bool(forKey: Keys.onboarding)
        if let name = defaults.string(forKey: Keys.provider), let kind = LLMProviderKind(rawValue: name),
           let saved = savedProvider(kind) {
            provider = saved
        }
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
            audioRetention: audioRetention,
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
        audioRetention = value.audioRetention ?? .ephemeral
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
        static let provider = "settings.llmProvider"
        static let vaultPath = "settings.vaultPath"
        static let llmPort = "settings.llmPort"
        static let llmContext = "settings.llmContext"
        static let autoStartLLM = "settings.autoStartLLM"
        static let deleteAudioAfterExport = "settings.deleteAudioAfterExport"
        static let audioRetention = "settings.audioRetention"
        static let notionParentPageID = "settings.notionParentPageID"
        static let notionCloudExportEnabled = "settings.notionCloudExportEnabled"
        static let liveCaptionsEnabled = "settings.liveCaptionsEnabled"
        static let onboarding = "settings.hasCompletedOnboarding"
    }
}
