import AppKit
import Foundation
import MeetingCore
import Observation

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let config: AppConfig
    let settings: AppSettings
    let session: RecordingSession
    let recording: RecordingViewModel
    let library: MeetingLibrary?
    let queue: ProcessingQueue

    var meetings: [LibraryMeeting] = []
    var selectedMeetingID: UUID? {
        didSet {
            UserDefaults.standard.set(selectedMeetingID?.uuidString, forKey: "selectedMeetingID")
        }
    }
    var errorMessage: String?
    var exportURL: URL?
    var isExporting = false
    var isOnboardingPresented: Bool
    private(set) var dataVersion = 0

    private init() {
        let config = AppConfig.live()
        self.config = config
        let settings = AppSettings(baseLLM: config.llm)
        self.settings = settings
        let session = RecordingSession(paths: config.paths)
        self.session = session
        self.recording = RecordingViewModel(session: session)
        let library = try? MeetingLibrary(paths: config.paths)
        self.library = library
        let queue = ProcessingQueue()
        self.queue = queue
        let saved = UserDefaults.standard.string(forKey: "selectedMeetingID").flatMap(UUID.init(uuidString:))
        self.selectedMeetingID = saved
        self.isOnboardingPresented = !settings.hasCompletedOnboarding

        queue.configure { [weak self] meetingID in
            guard let self else { return }
            try await self.process(meetingID: meetingID)
        }

        reloadMeetings()
        Log.info(.app, "app model ready")
    }
    var selectedMeeting: LibraryMeeting? {
        guard let selectedMeetingID else { return nil }
        return meetings.first { $0.id == selectedMeetingID }
    }

    var isProcessing: Bool { queue.isRunning }
    var canProcess: Bool { selectedMeetingID != nil && !queue.isRunning }

    func reloadMeetings() {
        reloadMeetings(syncFromDisk: true)
    }

    private func reloadMeetings(syncFromDisk: Bool) {
        guard let library else {
            errorMessage = MeetingLibraryError.openFailed("meeting library unavailable").localizedDescription
            return
        }
        do {
            if syncFromDisk {
                try library.syncFromDisk(recordingsDirectory: config.paths.recordings)
            }
            meetings = try library.meetings()
            if let selectedMeetingID, !meetings.contains(where: { $0.id == selectedMeetingID }) {
                self.selectedMeetingID = meetings.first?.id
            } else if selectedMeetingID == nil {
                selectedMeetingID = meetings.first?.id
            }
            dataVersion += 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func enqueueProcessing() {
        guard let selectedMeetingID else { return }
        queue.enqueue(selectedMeetingID)
    }

    func retryProcessing() {
        queue.retryLastFailure()
    }

    func cancelProcessing() {
        queue.cancel()
    }

    func exportSelected() {
        guard let library, let selectedMeetingID else { return }
        Task {
            isExporting = true
            defer { isExporting = false }
            do {
                let meeting = try MeetingMetadataStore.load(
                    id: selectedMeetingID,
                    in: config.paths.recordings
                )
                let result = try MeetingExportService.export(
                    meeting: meeting,
                    library: library,
                    options: MeetingExportOptions(
                        vaultDirectory: settings.vaultURL,
                        deleteAudio: settings.deleteAudioAfterExport
                    )
                )
                exportURL = result.exportURL
                NSWorkspace.shared.activateFileViewerSelecting([result.exportURL])
                reloadMeetings()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func copySelectedMarkdown() {
        guard let selectedMeetingID, let library else { return }
        do {
            let meeting = try MeetingMetadataStore.load(
                id: selectedMeetingID,
                in: config.paths.recordings
            )
            let notes = URL(fileURLWithPath: meeting.directory, isDirectory: true)
                .appendingPathComponent("notes.md")
            let text = try String(contentsOf: notes, encoding: .utf8)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        } catch {
            errorMessage = "Could not copy Markdown: \(error.localizedDescription)"
        }
    }

    func openLogs() {
        NSWorkspace.shared.open(config.paths.logs)
    }

    func openVault() {
        NSWorkspace.shared.open(settings.vaultURL)
    }

    func presentOnboarding() {
        isOnboardingPresented = true
    }

    func completeOnboarding() {
        settings.hasCompletedOnboarding = true
        isOnboardingPresented = false
    }

    private func process(meetingID: UUID) async throws {
        guard let library else {
            throw ProcessingError.libraryUnavailable
        }
        guard let meeting = try? MeetingMetadataStore.load(
            id: meetingID,
            in: config.paths.recordings
        ) else {
            throw ProcessingError.meetingUnavailable
        }

        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "MeetSummary processing"
        )
        defer { ProcessInfo.processInfo.endActivity(activity) }

        let progress: @Sendable (String) -> Void = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.queue.update(stage: message, progress: 0.35)
            }
        }

        queue.update(stage: "Transcribing…", progress: 0.1)
        Log.info(.app, "processing meeting \(meetingID.uuidString): transcription")
        let transcription = try await TranscriptionService(paths: config.paths).transcribe(
            meeting: meeting,
            tracks: Set(TrackKind.allCases),
            force: false,
            progress: progress
        )
        try Task.checkCancellation()
        try? library.refresh(meeting: meeting)

        queue.update(stage: "Diarizing…", progress: 0.5)
        Log.info(.app, "processing meeting \(meetingID.uuidString): diarization")
        let diarization = try await DiarizationService(paths: config.paths).diarize(
            meeting: meeting,
            transcript: transcription.transcript,
            options: DiarizationOptions(),
            progress: progress
        )
        try Task.checkCancellation()
        try? library.refresh(meeting: meeting)

        queue.update(stage: "Preparing summary…", progress: 0.7)
        let llmConfig = settings.llmConfig(base: config.llm)
        let client = LLMClient(config: llmConfig)
        var health = await client.health()
        var controller: LLMServerController?
        var startedByApp = false
        defer {
            if startedByApp {
                controller?.stop()
            }
        }

        if !health.isUp, settings.autoStartLLM {
            let server = LLMServerController()
            controller = server
            Log.info(.llm, "starting local llm for app processing")
            try server.start(config: llmConfig, logsDirectory: config.paths.logs)
            startedByApp = true
            health = await server.waitForHealth(config: llmConfig, timeout: 120)
        }
        guard health.isUp else {
            throw ProcessingError.llmUnavailable(
                llmConfig.modelsURL.absoluteString,
                health.reason ?? "not reachable"
            )
        }

        queue.update(stage: "Summarizing…", progress: 0.82)
        let speakers = try? SpeakerStore.load(
            from: URL(fileURLWithPath: meeting.directory, isDirectory: true)
        )
        let summaryResult = try await SummaryService(client: client).summarize(
            meeting: meeting,
            transcript: diarization.transcript,
            speakers: speakers,
            progress: progress
        )
        try Task.checkCancellation()

        let directory = URL(fileURLWithPath: meeting.directory, isDirectory: true)
        try SummaryStore.write(summaryResult.summary, to: directory)
        try MeetingExportService.writeNotes(meeting: meeting, library: library)
        queue.update(stage: "Refreshing library…", progress: 0.98)
        try library.syncFromDisk(recordingsDirectory: config.paths.recordings)
        reloadMeetings(syncFromDisk: false)
        Log.info(
            .app,
            "processing finished: \(summaryResult.usage.requests) requests, "
                + "\(summaryResult.usage.completionTokens) tokens"
        )
    }
}

enum ProcessingError: Error, LocalizedError {
    case libraryUnavailable
    case meetingUnavailable
    case llmUnavailable(String, String)

    var errorDescription: String? {
        switch self {
        case .libraryUnavailable:
            return "The meeting library is unavailable."
        case .meetingUnavailable:
            return "The meeting files are missing or corrupt."
        case .llmUnavailable(let url, let reason):
            return "The local LLM is not reachable at \(url): \(reason). Start it in Settings or enable automatic start."
        }
    }
}
