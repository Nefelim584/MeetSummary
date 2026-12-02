import AppKit
import MeetingCore
import SwiftUI

struct RecordingView: View {
    @State private var model = AppModel.shared.recording
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            if let error = model.errorMessage {
                banner(error, color: .red)
            }
            if let warning = model.warningMessage {
                banner(warning, color: .orange)
            }

            TextField("Meeting title", text: $model.title)
                .textFieldStyle(.roundedBorder)
                .disabled(model.isRecording || model.isBusy)

            controls
            levelMeters

            Label(
                "Use headphones to avoid echo and duplicated system audio.",
                systemImage: "headphones"
            )
            .font(.callout)
            .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button("Microphone Settings") {
                    openPrivacy("Privacy_Microphone")
                }
                Button("System Audio Settings") {
                    openPrivacy("Privacy_ScreenCapture")
                }
                Button("Refresh permissions") {
                    model.refreshPermissions()
                }
            }
            .font(.caption)

            Divider()
            output
            Spacer()
        }
        .padding(24)
        .frame(minWidth: 620, minHeight: 520)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Record a meeting")
                .font(.title2.bold())
            Text("Microphone and system audio are recorded as two independent tracks.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var controls: some View {
        HStack(spacing: 16) {
            Button(model.isRecording ? "Stop" : "Start") {
                if model.isRecording {
                    model.stop()
                } else {
                    model.start()
                }
            }
            .keyboardShortcut("r", modifiers: [.command])
            .disabled(model.isRecording ? model.isBusy : !model.canStart)

            Text(timeString(model.elapsed))
                .font(.system(.title2, design: .monospaced))
                .monospacedDigit()

            if model.isRecording {
                Label("Recording", systemImage: "record.circle")
                    .foregroundStyle(.red)
            } else {
                Text(model.state.rawValue.capitalized)
                    .foregroundStyle(.secondary)
            }
        }

        if model.state == .finished || model.state == .failed {
            Button(model.lastMeeting == nil ? "Close" : "Done — Open Meeting") {
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
        }

        if model.microphoneStatus == .denied || model.microphoneStatus == .restricted {
            Text("Microphone access is denied. Open Microphone Settings below.")
                .font(.callout)
                .foregroundStyle(.red)
        }
        if model.systemAudioStatus == .denied {
            Text("System audio access is denied. Open System Audio Settings below.")
                .font(.callout)
                .foregroundStyle(.red)
        }
    }

    private var levelMeters: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Levels")
                .font(.headline)
            LevelMeter(label: "Mic", level: model.levels.mic)
            LevelMeter(label: "System", level: model.levels.system)
        }
    }

    @ViewBuilder
    private var output: some View {
        if let meeting = model.lastMeeting {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Last meeting")
                        .font(.headline)
                    Spacer()
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([
                            URL(fileURLWithPath: meeting.directory)
                        ])
                    }
                }
                Text(meeting.title)
                Text(timeString(meeting.durationSeconds))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text(meeting.directory)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("Output directory")
                    .font(.headline)
                Text(AppModel.shared.config.paths.recordings.path)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private func banner(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(color)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private func timeString(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func openPrivacy(_ pane: String) {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?\(pane)"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}

private struct LevelMeter: View {
    let label: String
    let level: Float

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .frame(width: 55, alignment: .leading)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.15))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [.green, .yellow, .red],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(2, proxy.size.width * CGFloat(level)))
                }
            }
            .frame(height: 10)
            Text("\(Int(level * 100))%")
                .font(.caption.monospacedDigit())
                .frame(width: 40, alignment: .trailing)
        }
    }
}
