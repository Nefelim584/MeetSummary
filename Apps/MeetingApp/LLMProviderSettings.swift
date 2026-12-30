import MeetingAppCore
import MeetingCore
import SwiftUI

struct LLMProviderSettings: View {
    let app: AppModel
    @State private var draft = LLMProviderProfile()
    @State private var key = ""
    @State private var extraHeaders = ""
    @State private var models: [String] = []
    @State private var status = ""
    @State private var checking = false

    var body: some View {
        @Bindable var settings = app.settings
        Section("LLM Provider") {
            Label("Active: \(settings.provider.modeLabel)", systemImage: settings.provider.isRemote ? "network" : "desktopcomputer")
            Picker("Provider", selection: Binding(get: { draft.kind }, set: select)) {
                ForEach(LLMProviderKind.allCases, id: \.self) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            if draft.kind == .localManaged {
                Stepper("Port: \(settings.llmPort)", value: $settings.llmPort, in: 1_024...65_535)
                Stepper("Context: \(settings.llmContext)", value: $settings.llmContext,
                        in: 2_048...65_536, step: 1_024)
                Toggle("Start the local LLM automatically", isOn: $settings.autoStartLLM)
            } else {
                endpointFields
            }
            HStack {
                Button("Test connection & list models") { Task { await check() } }
                if checking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Save & use provider", action: activate)
                    .buttonStyle(.borderedProminent)
                    .disabled(app.queue.isRunning)
            }
            if !status.isEmpty { Text(status).font(.caption).textSelection(.enabled) }
            Text("Testing sends credentials, not meeting text. Remote summaries send transcript text only after confirmation. Audio processing stays local.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .disabled(checking)
        .onAppear { draft = settings.provider }
        .onChange(of: draft.credentialAccount) { _, _ in
            key = ""
            extraHeaders = ""
            models = []
            status = ""
        }
    }

    @ViewBuilder private var endpointFields: some View {
        TextField("API base URL", text: Binding(get: { draft.baseURL }, set: {
            draft.baseURL = $0
            draft.allowInsecureHTTP = false
        }))
        Toggle("Allow insecure HTTP for this endpoint", isOn: $draft.allowInsecureHTTP)
        if draft.allowInsecureHTTP {
            Label("HTTP exposes transcripts and credentials. Only use a trusted private network.",
                  systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
        }
        if draft.kind != .anthropic {
            Picker("Authentication", selection: $draft.authMode) {
                Text("No key").tag(LLMAuthMode.none)
                Text("Bearer token").tag(LLMAuthMode.bearer)
                Text("Custom header").tag(LLMAuthMode.customHeader)
            }
            if draft.authMode == .customHeader { TextField("Header name", text: $draft.authHeader) }
        }
        if draft.authMode != .none { SecureField("API key", text: $key) }
        SecureField("Extra headers (JSON)", text: $extraHeaders)
        Text("Leave blank to reuse credentials in Keychain for this URL and authentication mode. Example headers: {\"X-Title\":\"MeetSummary\"}.")
            .font(.caption).foregroundStyle(.secondary)
        Button("Remove saved credentials", role: .destructive, action: removeCredentials)
            .disabled(app.queue.isRunning)
        TextField("Model ID", text: $draft.modelID)
        if !models.isEmpty {
            Menu("Choose a discovered model (\(models.count))") {
                ForEach(models, id: \.self) { id in Button(id) { draft.modelID = id } }
            }
        }
        TextField("Context window (tokens)", value: $draft.contextSize, format: .number.grouping(.never))
    }

    private func select(_ kind: LLMProviderKind) {
        if let saved = app.settings.savedProvider(kind) {
            draft = saved
            return
        }
        switch kind {
        case .localManaged: draft = LLMProviderProfile()
        case .openAICompatible:
            draft = LLMProviderProfile(kind: kind, baseURL: "https://api.openai.com/v1", authMode: .bearer)
        case .anthropic:
            draft = LLMProviderProfile(kind: kind, baseURL: "https://api.anthropic.com/v1")
        case .ollamaNative:
            draft = LLMProviderProfile(kind: kind, baseURL: "http://127.0.0.1:11434")
        }
    }

    private func credentials(for profile: LLMProviderProfile) throws -> LLMCredentials {
        guard profile.kind != .localManaged else { return LLMCredentials() }
        var value = try LLMKeyStore(profile: profile).load()
        if !key.isEmpty { value.apiKey = key.trimmingCharacters(in: .whitespacesAndNewlines) }
        if !extraHeaders.isEmpty {
            guard let headers = try? JSONDecoder().decode([String: String].self, from: Data(extraHeaders.utf8)) else {
                throw LLMConfigError.provider("Extra headers must be a JSON object of string values.")
            }
            value.extraHeaders = headers
        }
        return value
    }

    private func check() async {
        checking = true
        defer { checking = false }
        do {
            let profile = try draft.validated(requireModel: false)
            let config = try app.settings.llmConfig(base: app.config.llm).configured(
                profile: profile, credentials: credentials(for: profile), allowRemote: true, requireModel: false
            )
            let health = await LLMClient(config: config).health(timeout: 12)
            models = Array(Set(health.models)).sorted()
            status = health.reason ?? (config.isManaged ? "Connected: \(models.joined(separator: ", "))" : "Connected. Found \(models.count) models.")
        } catch { status = error.localizedDescription }
    }

    private func activate() {
        do {
            let profile = try draft.validated()
            if profile.kind != .localManaged {
                let credentials = try credentials(for: profile)
                _ = try app.config.llm.configured(profile: profile, credentials: credentials, allowRemote: true)
                if !key.isEmpty || !extraHeaders.isEmpty {
                    try LLMKeyStore(profile: profile).save(credentials)
                }
            }
            try app.settings.activateProvider(profile)
            key = ""
            extraHeaders = ""
            status = "Saved. Active provider: \(profile.modeLabel)."
        } catch { status = error.localizedDescription }
    }

    private func removeCredentials() {
        do {
            let profile = try draft.validated(requireModel: false)
            try LLMKeyStore(profile: profile).save(LLMCredentials())
            key = ""
            extraHeaders = ""
            status = "Credentials removed for this endpoint."
        } catch { status = error.localizedDescription }
    }
}
