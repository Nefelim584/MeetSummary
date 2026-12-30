import AppKit
import MeetingAppCore
import MeetingCore
import SwiftUI

struct MeetingDetailView: View {
    let meeting: LibraryMeeting
    @Bindable var app: AppModel
    @State private var detail = MeetingDetailModel()

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [AppTheme.indigo, AppTheme.cyan],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(height: 2)
            header
            if let error = detail.errorMessage {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.bottom, 6)
            }
            if app.queue.currentMeetingID == meeting.id {
                processingBanner
            }
            Picker("View", selection: $detail.tab) {
                ForEach(MeetingDetailTab.allCases) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .tint(AppTheme.indigo)
            .padding(.horizontal)
            .padding(.bottom, 8)

            Divider()
            switch detail.tab {
            case .overview:
                overview
            case .transcript:
                TranscriptView(
                    detail: detail,
                    onSpeakersChanged: { app.refreshAfterMutation() }
                )
            case .summary:
                SummaryView(detail: detail, app: app)
            }
        }
        .task(id: meeting.id) {
            await detail.load(
                record: meeting,
                paths: app.config.paths,
                library: app.library
            )
        }
        .onChange(of: app.dataVersion) { _, _ in
            Task {
                await detail.load(
                    record: meeting,
                    paths: app.config.paths,
                    library: app.library
                )
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            AppMark(size: 42)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 10) {
                    Text(detail.metadata?.title ?? meeting.title)
                        .font(.title2.bold())
                    StatusPill(
                        text: meeting.processingStatus.capitalized,
                        color: statusColor
                    )
                }
                Text(
                    meeting.createdAt.formatted(date: .complete, time: .shortened)
                        + " · " + Format.duration(meeting.durationSeconds)
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                if !meeting.participants.isEmpty {
                    Text(meeting.participants.joined(separator: ", "))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button {
                app.enqueueProcessing()
            } label: {
                Label("Process", systemImage: "gearshape.2")
            }
            .buttonStyle(.borderedProminent)
            .tint(AppTheme.indigo)
            .keyboardShortcut("p", modifiers: [.command])
            .disabled(!canProcess)

            Button {
                app.exportSelected()
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.bordered)
            .tint(AppTheme.cyan)
            .keyboardShortcut("e", modifiers: [.command])
            .disabled(app.isExporting)

            Menu {
                Button("Copy Markdown") { app.copySelectedMarkdown() }
                Button("Copy & Open in Notion") { app.copyAndOpenNotion() }
                Button("Export to Notion…") { app.exportSelectedToNotion() }
                    .disabled(!app.settings.notionCloudExportEnabled)
                Button("Open vault") { app.openVault() }
                Button("Open logs") { app.openLogs() }
                SettingsLink { Label("Settings…", systemImage: "gearshape") }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .accessibilityLabel("More actions")
        }
        .padding()
        .background(.ultraThinMaterial)
    }

    private var canProcess: Bool {
        !app.queue.isRunning && !app.isPurgingAudio
            && (!detail.availableAudioTracks.isEmpty || detail.transcript != nil)
    }

    private var statusColor: Color {
        AppTheme.statusColor(for: meeting.processingStatus)
    }

    private var processingBanner: some View {
        HStack(spacing: 10) {
            ProgressView(value: app.queue.progress)
                .progressViewStyle(.linear)
            Text(app.queue.stage)
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Cancel") { app.cancelProcessing() }
                .buttonStyle(.borderless)
        }
        .padding(.horizontal)
        .padding(.bottom, 6)
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let metadata = detail.metadata {
                    GroupBox("Recording") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(metadata.directory)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                            if detail.availableAudioTracks.isEmpty {
                                AudioNotStoredLabel()
                            } else {
                                ForEach(metadata.tracks, id: \.fileName) { track in
                                    let exists = detail.availableAudioTracks.contains(track.kind)
                                    Label(
                                        "\(track.kind.displayName): \(track.fileName) "
                                            + "\(Int(track.sampleRate)) Hz · \(exists ? "present" : "missing")",
                                        systemImage: exists ? "waveform" : "exclamationmark.triangle"
                                    )
                                    .font(.callout)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                if let registry = detail.registry, !registry.speakers.isEmpty {
                    GroupBox("Speakers") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(registry.speakers) { speaker in
                                HStack {
                                    Circle()
                                        .fill(Color(hex: speaker.color))
                                        .frame(width: 9, height: 9)
                                    Text(speaker.displayName)
                                    Text("(\(speaker.id))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                if let summary = detail.summary {
                    GroupBox("Artifacts") {
                        VStack(alignment: .leading, spacing: 5) {
                            Label(
                                "Summary · \(summary.model) · \(summary.promptVersion)",
                                systemImage: "doc.text"
                            )
                            if let warning = summary.warnings.first {
                                Text(warning)
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    GroupBox("Summary") {
                        HStack {
                            Text("No summary yet.")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Process meeting") { app.enqueueProcessing() }
                                .disabled(!canProcess)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding()
        }
    }
}

private struct AudioNotStoredLabel: View {
    var body: some View {
        Label("Audio not stored (deleted)", systemImage: "speaker.slash")
            .font(.callout)
            .foregroundStyle(.secondary)
    }
}

struct TranscriptView: View {
    @Bindable var detail: MeetingDetailModel
    let onSpeakersChanged: () -> Void
    @State private var playback = AudioPlaybackModel()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Search transcript", text: $detail.searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 320)
                Spacer()
                if detail.metadata != nil, detail.availableAudioTracks.isEmpty {
                    AudioNotStoredLabel()
                } else if playback.isPlaying {
                    Button("Stop audio") { playback.stop() }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)

            if let registry = detail.registry, !registry.speakers.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(registry.speakers) { speaker in
                            SpeakerRenameRow(
                                speaker: speaker,
                                detail: detail,
                                onRenamed: onSpeakersChanged
                            )
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                }
            }

            if detail.filteredSegments.isEmpty {
                ContentUnavailableView(
                    detail.transcript == nil ? "No transcript" : "No matches",
                    systemImage: "text.magnifyingglass",
                    description: Text(
                        detail.transcript != nil
                            ? "Try a different search."
                            : detail.availableAudioTracks.isEmpty
                                ? "This meeting has no stored audio to transcribe."
                                : "Process this meeting to generate a transcript."
                    )
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(detail.filteredSegments.enumerated()), id: \.offset) { _, entry in
                            TranscriptRow(
                                track: entry.track,
                                segment: entry.segment,
                                detail: detail,
                                onPlay: {
                                    guard let metadata = detail.metadata else { return }
                                    playback.play(
                                        meeting: metadata,
                                        track: entry.track,
                                        at: entry.segment.startTime
                                    )
                                }
                            )
                        }
                    }
                    .padding()
                }
            }
            if !detail.availableAudioTracks.isEmpty, let error = playback.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal)
                    .padding(.bottom, 6)
            }
        }
        .onChange(of: detail.availableAudioTracks) { _, available in
            if let track = playback.activeTrack, !available.contains(track) { playback.stop() }
        }
        .onDisappear { playback.stop() }
    }
}

private struct TranscriptRow: View {
    let track: TrackKind
    let segment: TranscriptSegment
    let detail: MeetingDetailModel
    let onPlay: () -> Void

    private var speakerID: String {
        segment.speaker ?? (track == .mic ? "me" : "them")
    }

    private var hasLowConfidence: Bool {
        segment.warnings.contains {
            $0.kind == .lowConfidence || $0.kind == .speakerUncertain
        }
    }

    private var hasOverlap: Bool {
        segment.warnings.contains { $0.kind == .speakerOverlap }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button(action: onPlay) {
                Text(Format.timestamp(segment.startTime))
                    .font(.caption.monospacedDigit())
            }
            .buttonStyle(.borderless)
            .disabled(!detail.availableAudioTracks.contains(track))
            .accessibilityLabel("Play from \(Format.timestamp(segment.startTime))")

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(detail.displayName(for: speakerID))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Color(hex: detail.colorHex(for: speakerID)))
                    if hasLowConfidence {
                        Label("Low confidence", systemImage: "questionmark.circle")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.orange)
                            .help("Low confidence speaker assignment")
                    }
                    if hasOverlap {
                        Label("Overlap", systemImage: "person.2")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.orange)
                            .help("Speaker overlap detected")
                    }
                }
                Text(segment.text)
                    .textSelection(.enabled)
                    .font(.body)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SpeakerRenameRow: View {
    let speaker: SpeakerInfo
    let detail: MeetingDetailModel
    let onRenamed: () -> Void
    @State private var name: String
    @State private var isEditing = false

    init(
        speaker: SpeakerInfo,
        detail: MeetingDetailModel,
        onRenamed: @escaping () -> Void
    ) {
        self.speaker = speaker
        self.detail = detail
        self.onRenamed = onRenamed
        _name = State(initialValue: speaker.displayName)
    }

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(Color(hex: speaker.color))
                .frame(width: 8, height: 8)
            if isEditing {
                TextField("Speaker name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 100)
                    .onSubmit { commitRename() }
                Button("Save") { commitRename() }
                    .buttonStyle(.borderless)
            } else {
                Button(name) { isEditing = true }
                    .buttonStyle(.borderless)
                    .help("Rename \(speaker.id)")
            }
        }
        .font(.caption)
        .accessibilityLabel("Speaker \(speaker.id), \(name)")
        .onChange(of: speaker.displayName) { _, newValue in
            if !isEditing {
                name = newValue
            }
        }
    }

    private func commitRename() {
        let candidate = name
        Task {
            if await detail.saveSpeakerName(speakerID: speaker.id, name: candidate) {
                onRenamed()
            }
            isEditing = false
        }
    }
}
