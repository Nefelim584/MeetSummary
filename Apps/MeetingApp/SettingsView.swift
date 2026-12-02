import AppKit
import MeetingCore
import SwiftUI

struct SettingsView: View {
    @State private var app = AppModel.shared
    @State private var healthText = "Not checked"
    @State private var isChecking = false
    @State private var showDoctor = false

    var body: some View {
        @Bindable var settings = app.settings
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
                Stepper("Port: \(settings.llmPort)", value: $settings.llmPort, in: 1_024...65_535)
                Stepper("Context: \(settings.llmContext)", value: $settings.llmContext, in: 2_048...65_536, step: 1_024)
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
                Text("The model is only contacted at 127.0.0.1; no audio or text leaves this Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Transcription") {
                Picker("ASR engine", selection: $settings.asrEngine) {
                    Text("Parakeet TDT 0.6B v3").tag("parakeet-tdt-0.6b-v3")
                }
                Picker("Language hint", selection: $settings.languageHint) {
                    Text("Auto").tag("auto")
                    Text("English").tag("en")
                    Text("Russian").tag("ru")
                }
                Text("Parakeet currently auto-detects language; the hint is stored for the ASR fallback.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Privacy") {
                Toggle("Delete audio after export", isOn: $settings.deleteAudioAfterExport)
                Text("Off by default. The transcript, summary, and notes remain available.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Diagnostics") {
                Button("Run Doctor") { showDoctor = true }
                Button("Show Onboarding") { app.presentOnboarding() }
                Button("Open Logs") { app.openLogs() }
                Text("Transcript text is never written to the logs.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 580, height: 520)
        .sheet(isPresented: $showDoctor) {
            DoctorView()
                .frame(minWidth: 760, minHeight: 580)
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
