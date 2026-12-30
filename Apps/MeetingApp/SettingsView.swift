import AppKit
import MeetingAppCore
import MeetingCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @State private var app = AppModel.shared
    @State private var healthText = "Not checked"
    @State private var isChecking = false
    @State private var showDoctor = false
    @State private var notionToken = NotionTokenStore.load() ?? ""
    @State private var notionTokenStatus = ""
    @State private var diagnosticsStatus = ""

    var body: some View {
        @Bindable var settings = app.settings
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                AppMark(size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Settings")
                        .font(.title2.bold())
                    Text("Local-first meeting studio")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open Notion") { openNotion() }
                    .buttonStyle(.bordered)
                    .tint(AppTheme.violet)
            }
            .padding()
            .background(.ultraThinMaterial)
            Form {
                Section("Storage") {
                    TextField("Obsidian vault", text: $settings.vaultPath)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Open vault") { app.openVault() }
                        Button("Open logs") { app.openLogs() }
                    }
                    LabeledContent("Recordings", value: app.config.paths.recordings.path)
                        .font(.caption)
                        .textSelection(.enabled)
                }

                Section("Local LLM") {
                    Stepper(
                        "Port: \(settings.llmPort)", value: $settings.llmPort, in: 1_024...65_535)
                    Stepper(
                        "Context: \(settings.llmContext)", value: $settings.llmContext,
                        in: 2_048...65_536,
                        step: 1_024)
                    Toggle("Start the local LLM automatically", isOn: $settings.autoStartLLM)
                    HStack {
                        Button("Check LLM") {
                            Task { await checkLLM() }
                        }
                        .disabled(isChecking)
                        if isChecking { ProgressView().controlSize(.small) }
                        Text(healthText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(
                        "The model is only contacted at 127.0.0.1; no audio or text leaves this Mac."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Section("Live captions") {
                    Toggle(
                        "Show live captions while recording", isOn: $settings.liveCaptionsEnabled)
                    Text(
                        "Live text is provisional and may repeat or miss words. "
                            + "The offline transcript remains the source of truth."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Section("Notion") {
                    Toggle("Allow Notion cloud export", isOn: $settings.notionCloudExportEnabled)
                    Text(
                        "Uploads the meeting title, summary, and transcript to notion.so. "
                            + "The rest of the pipeline stays local."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    TextField("Parent page ID", text: $settings.notionParentPageID)
                    SecureField("Integration token", text: $notionToken)
                    HStack {
                        Button("Save token") { saveNotionToken() }
                        Button("Remove token") {
                            NotionTokenStore.delete()
                            notionToken = ""
                            notionTokenStatus = "Token removed."
                        }
                        Button("Open Notion") { openNotion() }
                    }
                    if !notionTokenStatus.isEmpty {
                        Text(notionTokenStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(
                        "Create an integration at notion.so/my-integrations, share the parent "
                            + "page with it, then paste the page ID and token here."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Section("Privacy") {
                    Picker("New recording audio", selection: $settings.audioRetention) {
                        Text("Delete after processing").tag(AudioRetentionPolicy.ephemeral)
                        Text("Keep for 24 hours").tag(AudioRetentionPolicy.ttl(hours: 24))
                        if case .ttl(let hours) = settings.audioRetention, hours != 24 {
                            Text("Keep for \(hours) hours").tag(settings.audioRetention)
                        }
                        Text("Keep for playback").tag(AudioRetentionPolicy.keep)
                    }
                    Text(
                        "Audio is temporarily written to disk. By default it is deleted after "
                            + "transcription and speaker labeling. Unfinished recordings expire after "
                            + "24 hours. Cleanup runs on launch and hourly while open."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Toggle("Delete audio after export", isOn: $settings.deleteAudioAfterExport)
                    Text("Off by default. The transcript, summary, and notes remain available.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Purge all audio files now…", role: .destructive) {
                        app.purgeAllAudio()
                    }
                    .disabled(app.isPurgingAudio || app.queue.isRunning || app.isExporting
                        || app.recording.isRecording || app.recording.isBusy)
                    if let status = app.purgeStatus {
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Delete all meeting data…", role: .destructive) {
                        app.deleteAllMeetingData()
                    }
                    .disabled(app.queue.isRunning || app.recording.isRecording || app.recording.isBusy)
                }

                Section("Diagnostics") {
                    Text("MeetSummary \(AppInfo.version) (build \(AppInfo.build))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Run Doctor") { showDoctor = true }
                    Button("Show Onboarding") { app.presentOnboarding() }
                    HStack {
                        Button("Export settings…") { exportSettings() }
                        Button("Import settings…") { importSettings() }
                    }
                    HStack {
                        Button("Export diagnostics…") {
                            Task { await app.exportDiagnostics() }
                        }
                        Button("Export logs…") {
                            Task { await app.exportLogs() }
                        }
                        Button("Open Logs") { app.openLogs() }
                    }
                    if !diagnosticsStatus.isEmpty {
                        Text(diagnosticsStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text("Settings export excludes the Notion token and onboarding state. "
                        + "Transcript text is never written to the logs.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
        .frame(width: 620, height: 680)
        .background(AppBackground())
        .sheet(isPresented: $showDoctor) {
            DoctorView()
                .frame(minWidth: 760, minHeight: 580)
        }
    }

    private func exportSettings() {
        let panel = NSSavePanel()
        panel.title = "Export MeetSummary settings"
        panel.nameFieldStringValue = "MeetSummary-Settings.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try app.settings.snapshot.encoded().write(to: url, options: .atomic)
            diagnosticsStatus = "Settings exported (token excluded)."
        } catch {
            diagnosticsStatus = error.localizedDescription
        }
    }

    private func importSettings() {
        let panel = NSOpenPanel()
        panel.title = "Import MeetSummary settings"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let snapshot = try AppSettingsSnapshot.decode(data)
            app.settings.apply(snapshot)
            diagnosticsStatus = "Settings imported. Notion token is unchanged."
        } catch {
            diagnosticsStatus = error.localizedDescription
        }
    }

    private func saveNotionToken() {
        do {
            try NotionTokenStore.save(notionToken)
            notionTokenStatus = "Token saved to the macOS Keychain."
        } catch {
            notionTokenStatus = error.localizedDescription
        }
    }

    private func openNotion() {
        if !AppPlatformAdapter.openNotion() {
            notionTokenStatus = "Notion is not installed or cannot be opened."
        }
    }

    private func checkLLM() async {
        isChecking = true
        defer { isChecking = false }
        let client = LLMClient(config: app.settings.llmConfig(base: app.config.llm))
        let health = await client.health()
        switch health {
        case .up(let models):
            healthText = "Running: \(models.joined(separator: ", "))"
        case .down(let reason):
            healthText = "Down: \(reason)"
        }
    }
}
