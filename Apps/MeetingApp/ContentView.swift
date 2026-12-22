import AppKit
import MeetingCore
import SwiftUI

struct ContentView: View {
    @State private var app = AppModel.shared
    @State private var showRecording = false

    var body: some View {
        @Bindable var app = app
        NavigationSplitView {
            MeetingSidebar(app: app, showRecording: $showRecording)
                .navigationSplitViewColumnWidth(min: 250, ideal: 300)
        } detail: {
            ZStack {
                AppBackground()
                if let meeting = app.selectedMeeting {
                    MeetingDetailView(meeting: meeting, app: app)
                        .id("\(meeting.id.uuidString)-\(app.dataVersion)")
                } else {
                    WelcomeView(showRecording: $showRecording)
                }
            }
        }
        .background(AppBackground())
        .frame(minWidth: 980, minHeight: 640)
        .sheet(isPresented: $showRecording, onDismiss: {
            app.reloadMeetings()
            if let id = app.recording.consumeFinishedMeetingID() {
                app.selectedMeetingID = id
            }
        }) {
            RecordingView()
                .frame(minWidth: 680, minHeight: 560)
                .interactiveDismissDisabled(app.recording.isRecording || app.recording.isBusy)
        }
        .sheet(isPresented: $app.isOnboardingPresented) {
            OnboardingView()
                .interactiveDismissDisabled()
        }
        .alert(
            "MeetSummary",
            isPresented: Binding(
                get: { app.errorMessage != nil },
                set: { if !$0 { app.errorMessage = nil } }
            )
        ) {
            Button("OK") { app.errorMessage = nil }
        } message: {
            Text(app.errorMessage ?? "")
        }
        .onChange(of: app.recording.autoDismissToken) { _, _ in
            guard showRecording else { return }
            showRecording = false
        }
    }
}

private struct WelcomeView: View {
    @Binding var showRecording: Bool

    var body: some View {
        VStack(spacing: 18) {
            AppMark(size: 74)
            Text("MeetSummary")
                .font(.system(size: 38, weight: .bold, design: .rounded))
                .foregroundStyle(AppTheme.accent)
            Text("Record, transcribe, diarize, and summarize meetings without leaving your Mac.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
            Button {
                showRecording = true
            } label: {
                Label("Record a meeting", systemImage: "record.circle.fill")
                    .padding(.horizontal, 10)
            }
            .buttonStyle(.borderedProminent)
            .tint(AppTheme.indigo)
            .controlSize(.large)
            .keyboardShortcut("r", modifiers: [.command])

            HStack(spacing: 10) {
                featureChip("On-device ASR", "cpu")
                featureChip("Local LLM", "sparkles")
                featureChip("Two tracks", "waveform")
                featureChip("No cloud", "lock.shield")
            }
            .padding(.top, 6)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func featureChip(_ title: String, _ icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.06)))
    }
}

private struct MeetingSidebar: View {
    @Bindable var app: AppModel
    @Binding var showRecording: Bool
    @State private var search = ""

    private var filtered: [LibraryMeeting] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return app.meetings }
        return app.meetings.filter {
            $0.title.lowercased().contains(query)
                || $0.participants.joined(separator: " ").lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    AppMark(size: 34)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("MeetSummary")
                            .font(.headline)
                        Text("Local meeting studio")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        showRecording = true
                    } label: {
                        Image(systemName: "record.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.white)
                            .padding(8)
                            .background(AppTheme.warm, in: Circle())
                            .shadow(color: AppTheme.coral.opacity(0.35), radius: 8, y: 3)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Record a new meeting")
                    .keyboardShortcut("r", modifiers: [.command])
                }
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Search meetings", text: $search)
                        .textFieldStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.primary.opacity(0.06))
                )
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 6)

            if app.meetings.isEmpty {
                ContentUnavailableView(
                    "No meetings",
                    systemImage: "tray",
                    description: Text("Your local recordings will appear here.")
                )
            } else {
                List(selection: $app.selectedMeetingID) {
                    ForEach(filtered) { meeting in
                        MeetingRow(meeting: meeting)
                            .tag(meeting.id)
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            }

            Divider()
            queueFooter
        }
        .background(.ultraThinMaterial)
    }

    @ViewBuilder
    private var queueFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            if app.queue.isRunning {
                HStack {
                    ProgressView(value: app.queue.progress)
                        .progressViewStyle(.linear)
                    Button("Cancel") { app.cancelProcessing() }
                        .buttonStyle(.borderless)
                }
                Text(app.queue.stage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Elapsed \(timeString(app.queue.elapsed)) · one heavy job at a time")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else if let error = app.queue.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(3)
                HStack {
                    Button("Retry") { app.retryProcessing() }
                    Button("Dismiss") { app.queue.clearError() }
                }
                .font(.caption)
            } else {
                Text("Local processing · one heavy job at a time · 16 GB target")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                if app.queue.pendingCount > 0 {
                    Text("\(app.queue.pendingCount) meeting(s) queued")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
    }

    private func timeString(_ seconds: TimeInterval) -> String {
        String(format: "%02d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }
}

private struct MeetingRow: View {
    let meeting: LibraryMeeting

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(statusColor)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 3) {
                Text(meeting.title)
                    .lineLimit(1)
                    .font(.body.weight(.semibold))
                HStack(spacing: 6) {
                    Text(meeting.createdAt.formatted(date: .abbreviated, time: .shortened))
                    Text("·")
                    Text(meeting.processingStatus.capitalized)
                        .foregroundStyle(statusColor)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if !meeting.participants.isEmpty {
                    Text(meeting.participants.joined(separator: ", "))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.primary.opacity(0.05))
        )
        .accessibilityElement(children: .combine)
    }

    private var statusColor: Color {
        switch meeting.processingStatus {
        case "exported": return AppTheme.mint
        case "summarized": return AppTheme.cyan
        case "diarized": return AppTheme.indigo
        case "transcribed": return AppTheme.violet
        case "failed": return AppTheme.coral
        default: return .secondary
        }
    }
}
