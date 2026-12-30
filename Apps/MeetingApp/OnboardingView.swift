import AppKit
import MeetingCore
import Observation
import SwiftUI

struct OnboardingView: View {
    @State private var app = AppModel.shared
    @State private var model = OnboardingModel()
    @State private var showDoctor = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                AppMark(size: 46)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to MeetSummary")
                        .font(.title.bold())
                    Text("Everything runs locally on this Mac. Nothing is uploaded.")
                        .foregroundStyle(.secondary)
                }
            }

            if let error = model.errorMessage {
                Text(error)
                    .foregroundStyle(.red)
            }

            VStack(spacing: 10) {
                checkRow(
                    "Microphone",
                    ready: model.microphone == .authorized,
                    detail: microphoneText,
                    action: "Open Settings"
                ) { openPrivacy("Privacy_Microphone") }
                checkRow(
                    "System audio",
                    ready: model.systemAudio == .authorized,
                    detail: systemAudioText,
                    action: model.systemAudio == .notDetermined ? "Request" : "Open Settings"
                ) {
                    if model.systemAudio == .notDetermined {
                        Task { await model.requestSystemAudio() }
                    } else {
                        openPrivacy("Privacy_ScreenCapture")
                    }
                }
                checkRow(
                    "Transcription models",
                    ready: model.modelsReady,
                    detail: model.modelsReady
                        ? "Parakeet, diarization, and Silero VAD models found"
                        : model.downloadStatus,
                    action: model.isDownloading ? "Downloading…" : "Download models"
                ) { Task { await model.prepareModels(app: app) } }
                checkRow(
                    "Local LLM",
                    ready: model.llmReady,
                    detail: model.llmStatus,
                    action: "Check again"
                ) { Task { await model.refresh(app: app) } }
                checkRow(
                    "Obsidian vault",
                    ready: model.vaultWritable,
                    detail: model.vaultWritable ? app.settings.vaultURL.path : "Choose a writable vault in Settings",
                    action: "Open Settings"
                ) { openSettings() }
                checkRow(
                    "Disk space",
                    ready: model.diskOK,
                    detail: model.diskText,
                    action: "Check again"
                ) { Task { await model.refresh(app: app) } }
            }

            HStack {
                Button("Refresh") { Task { await model.refresh(app: app) } }
                    .disabled(model.isChecking)
                Button("Run Doctor") { showDoctor = true }
                if model.isChecking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Continue") {
                    app.completeOnboarding()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 620, height: 560)
        .background(AppBackground())
        .task { await model.refresh(app: app) }
        .sheet(isPresented: $showDoctor) {
            DoctorView()
                .frame(minWidth: 760, minHeight: 580)
        }
    }

    private var systemAudioText: String {
        switch model.systemAudio {
        case .authorized: return "Permission granted"
        case .denied: return "Denied — enable in System Settings"
        case .notDetermined: return "Will be requested on first recording"
        case .unavailable: return "macOS will ask on first recording"
        }
    }

    private var microphoneText: String {
        switch model.microphone {
        case .authorized: return "Permission granted"
        case .notDetermined: return "Will be requested on first recording"
        case .denied: return "Denied — enable in System Settings"
        case .restricted: return "Restricted by system policy"
        case .unknown: return "Status unknown"
        }
    }

    private func checkRow(
        _ title: String,
        ready: Bool,
        detail: String,
        action: String,
        actionHandler: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: ready ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ready ? .green : .orange)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(action, action: actionHandler)
                .buttonStyle(.borderless)
        }
    }

    private func openPrivacy(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}

@MainActor
@Observable
final class OnboardingModel {
    var microphone = MicrophonePermission.current()
    var systemAudio = SystemAudioPermission.current()
    var modelsReady = false
    var llmReady = false
    var llmStatus = "Not checked"
    var downloadStatus = "Not downloaded"
    var isDownloading = false
    var vaultWritable = false
    var diskOK = true
    var diskText = "Checking…"
    var isChecking = false
    var errorMessage: String?

    func refresh(app: AppModel) async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        errorMessage = nil
        microphone = MicrophonePermission.current()
        systemAudio = SystemAudioPermission.current()
        let paths = app.config.paths
        let llmModelPath = app.settings.llmConfig(base: app.config.llm).modelPath
        let vault = app.settings.vaultURL

        let localChecks = await Task.detached(priority: .userInitiated) {
            let health = ModelHealth.check(paths: paths, llmModelPath: llmModelPath)
            var writable = false
            do {
                try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
                let probe = vault.appendingPathComponent(".meetsummary-onboarding-\(UUID().uuidString)")
                try Data("ok".utf8).write(to: probe)
                try FileManager.default.removeItem(at: probe)
                writable = true
            } catch {
                writable = false
            }
            let system = SystemInfo.current()
            return (health, writable, system.freeDiskBytes)
        }.value

        modelsReady = localChecks.0.isReadyForProcessing
        if isDownloading {
            downloadStatus = "Preparing models…"
        } else if !modelsReady {
            downloadStatus = localChecks.0.missing.isEmpty
                ? "Not downloaded"
                : "Missing: \(localChecks.0.missing.joined(separator: ", "))"
        }
        vaultWritable = localChecks.1

        if let free = localChecks.2 {
            diskOK = free > RecordingSession.minimumFreeDiskBytes
            diskText = "\(Format.bytes(free)) free"
        } else {
            diskOK = false
            diskText = "Could not determine free space"
        }

        let client = LLMClient(config: app.settings.llmConfig(base: app.config.llm))
        switch await client.health() {
        case .up(let models):
            llmReady = true
            llmStatus = models.isEmpty ? "Running" : models.joined(separator: ", ")
        case .down(let reason):
            llmReady = false
            llmStatus = "Not reachable: \(reason)"
        }
    }

    func requestSystemAudio() async {
        systemAudio = await SystemAudioPermission.request()
    }

    func prepareModels(app: AppModel) async {
        guard !isDownloading else { return }
        isDownloading = true
        downloadStatus = "Starting model download…"
        defer { isDownloading = false }
        do {
            let asrDirectory = app.config.paths.models.appendingPathComponent(
                ASRModelInfo.modelFolderName,
                isDirectory: true
            )
            let asr = ParakeetUltraEngine(modelDirectory: asrDirectory)
            try await asr.loadModels { [weak self] message in
                Task { @MainActor [weak self] in self?.downloadStatus = message }
            }
            await asr.unload()

            let diarizer = FluidOfflineDiarizerEngine(modelDirectory: app.config.paths.models)
            try await diarizer.loadModels { [weak self] message in
                Task { @MainActor [weak self] in self?.downloadStatus = message }
            }
            await diarizer.unload()

            downloadStatus = "Downloading Silero VAD…"
            try await ModelHealth.downloadSileroVAD(paths: app.config.paths)

            let health = ModelHealth.check(
                paths: app.config.paths,
                llmModelPath: app.settings.llmConfig(base: app.config.llm).modelPath
            )
            modelsReady = health.isReadyForProcessing
            downloadStatus = modelsReady ? "Models ready" : "Models incomplete"
        } catch {
            modelsReady = false
            downloadStatus = "Download failed: \(error.localizedDescription)"
            errorMessage = error.localizedDescription
        }
    }
}
