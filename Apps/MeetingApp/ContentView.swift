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
            if let meeting = app.selectedMeeting {
                MeetingDetailView(meeting: meeting, app: app)
                    .id("\(meeting.id.uuidString)-\(app.dataVersion)")
            } else {
                WelcomeView(showRecording: $showRecording)
            }
        }
        .frame(minWidth: 980, minHeight: 640)
        .sheet(isPresented: $showRecording, onDismiss: {
            app.reloadMeetings()
            if let id = app.recording.lastMeeting?.id {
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
        .onChange(of: app.recording.lastMeeting?.id) { _, id in
            guard id != nil else { return }
            showRecording = false
        }
    }
}

private struct WelcomeView: View {
    @Binding var showRecording: Bool

    var body: some View {
        ContentUnavailableView {
            Label("No meeting selected", systemImage: "waveform")
        } description: {
            Text("Record a meeting or choose one from the library.")
        } actions: {
            Button("Record a meeting") { showRecording = true }
                .keyboardShortcut("r", modifiers: [.command])
        }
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
            HStack {
                Text("Meetings")
                    .font(.headline)
                Spacer()
                Button {
                    showRecording = true
                } label: {
                    Label("Record", systemImage: "record.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Record a new meeting")
                .keyboardShortcut("r", modifiers: [.command])
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)

            TextField("Search meetings", text: $search)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)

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
            }

            Divider()
            queueFooter
        }
        .background(.bar)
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
        VStack(alignment: .leading, spacing: 3) {
            Text(meeting.title)
                .lineLimit(1)
                .font(.body.weight(.medium))
            HStack(spacing: 6) {
                Text(meeting.createdAt.formatted(date: .abbreviated, time: .shortened))
                Text("·")
                Text(meeting.processingStatus.capitalized)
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
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}
