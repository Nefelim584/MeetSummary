import AppKit
import Foundation
import MeetingCore
import Observation
import UniformTypeIdentifiers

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
    @ObservationIgnored private let llmServer = LLMServerController()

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
        let liveDependencies = LiveCaptionDependencies.live(paths: config.paths)
        let liveModelDirectory = config.paths.models.appendingPathComponent(
            ASRModelInfo.modelFolderName,
            isDirectory: true
        )
        self.recording = RecordingViewModel(
            session: session,
            isLiveCaptionsEnabled: { settings.liveCaptionsEnabled },
            makeLiveService: {
                LiveCaptionService(dependencies: liveDependencies)
            },
            liveModelsAvailable: {
                FileManager.default.fileExists(atPath: liveModelDirectory.path)
            }
        )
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
        Task {
            await recording.stopLiveCaptions()
            queue.enqueue(selectedMeetingID)
        }
    }

    func retryProcessing() {
        queue.retryLastFailure()
    }

    func cancelProcessing() {
        queue.cancel()
    }

    func terminateLLMServerForExit() {
        llmServer.terminateImmediately()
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

    func deleteAllMeetingData() {
        guard !queue.isRunning, !recording.isRecording, !recording.isBusy else {
            errorMessage = "Stop recording and wait for processing to finish first."
            return
        }
        guard library != nil else {
            errorMessage = "The meeting library is unavailable."
            return
        }

        let confirmation = NSAlert()
        confirmation.messageText = "Delete all meeting data?"
        confirmation.informativeText = "This removes recordings, transcripts, summaries, "
            + "and local notes. Settings, models, and Obsidian exports stay. "
            + "This cannot be undone."
        confirmation.alertStyle = .critical
        confirmation.addButton(withTitle: "Delete All")
        confirmation.addButton(withTitle: "Cancel")
        guard confirmation.runModal() == .alertFirstButtonReturn else { return }

        Task {
            do {
                guard let library else { return }
                for meeting in meetings {
                    try library.delete(
                        meetingID: meeting.id,
                        recordingsDirectory: config.paths.recordings,
                        deleteFiles: true
                    )
                }
                let fileManager = FileManager.default
                if let contents = try? fileManager.contentsOfDirectory(
                    at: config.paths.recordings,
                    includingPropertiesForKeys: nil
                ) {
                    for url in contents where url.hasDirectoryPath {
                        try? fileManager.removeItem(at: url)
                    }
                }
                try? fileManager.removeItem(
                    at: config.paths.appSupport.appendingPathComponent(
                        "TranscriptionCache",
                        isDirectory: true
                    )
                )
                selectedMeetingID = nil
                reloadMeetings(syncFromDisk: false)
                Log.info(.app, "deleted all meeting data")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func copyAndOpenNotion() {
        copySelectedMarkdown()
        guard errorMessage == nil else { return }
        openNotionApp()
    }

    func exportSelectedToNotion() {
        guard let selectedMeetingID else { return }
        guard settings.notionCloudExportEnabled else {
            errorMessage = "Enable Notion cloud export in Settings → Notion first."
            return
        }
        guard let token = notionToken() else {
            errorMessage = "Add a Notion integration token in Settings → Notion."
            return
        }
        let parentPageID = settings.notionParentPageID
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !parentPageID.isEmpty else {
            errorMessage = "Add a Notion parent page ID in Settings → Notion."
            return
        }

        let confirmation = NSAlert()
        confirmation.messageText = "Upload this meeting to Notion?"
        confirmation.informativeText = "The title, summary, and transcript will be sent to "
            + "notion.so. The recording and local notes stay on this Mac."
        confirmation.addButton(withTitle: "Upload")
        confirmation.addButton(withTitle: "Cancel")
        guard confirmation.runModal() == .alertFirstButtonReturn else { return }

        Task {
            isExporting = true
            defer { isExporting = false }
            do {
                let meeting = try MeetingMetadataStore.load(
                    id: selectedMeetingID,
                    in: config.paths.recordings
                )
                let directory = URL(fileURLWithPath: meeting.directory, isDirectory: true)
                let transcript = try? TranscriptStore.load(from: directory)
                let summary = SummaryStore.loadIfPresent(from: directory)
                let speakers = try? SpeakerStore.load(from: directory)
                guard transcript != nil || summary != nil else {
                    errorMessage = "Process the meeting before exporting to Notion."
                    return
                }

                let service = NotionExportService(
                    config: NotionExportConfig(
                        token: token,
                        parentPageID: parentPageID
                    )
                )
                let result = try await service.export(
                    meeting: meeting,
                    summary: summary,
                    transcript: transcript,
                    speakers: speakers
                )
                exportURL = result.url
                NSWorkspace.shared.open(result.url)
                Log.info(.app, "notion export: \(result.blockCount) blocks")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func notionToken() -> String? {
        if let token = NotionTokenStore.load(), !token.isEmpty {
            return token
        }
        if let token = ProcessInfo.processInfo.environment["MEETSUM_NOTION_TOKEN"],
           !token.isEmpty {
            return token
        }
        return nil
    }

    private func openNotionApp() {
        guard let url = URL(string: "notion://") else { return }
        if !NSWorkspace.shared.open(url) {
            errorMessage = "Notion is not installed or cannot be opened."
        }
    }

    func exportDiagnostics() async {
        let panel = NSSavePanel()
        panel.title = "Export MeetSummary diagnostics"
        panel.nameFieldStringValue = "MeetSummary-Diagnostics-"
            + Date.now.formatted(.iso8601.year().month().day())
            + ".zip"
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        let paths = config.paths
        let llmModelPath = settings.llmConfig(base: config.llm).modelPath
        let meetingCount = meetings.count
        let settingsSnapshot = settings.snapshot
        let vaultPath = settings.vaultURL.path

        do {
            try await Task.detached(priority: .userInitiated) {
                let fileManager = FileManager.default
                let staging = fileManager.temporaryDirectory.appendingPathComponent(
                    "MeetSummaryDiagnostics-\(UUID().uuidString)",
                    isDirectory: true
                )
                defer { try? fileManager.removeItem(at: staging) }

                try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
                let system = SystemInfo.current()
                let health = ModelHealth.check(paths: paths, llmModelPath: llmModelPath)
                let report = DiagnosticsReport(
                    macOSVersion: system.osVersion.description,
                    architecture: system.architecture,
                    physicalMemoryBytes: system.physicalMemoryBytes,
                    freeDiskBytes: system.freeDiskBytes,
                    meetingCount: meetingCount,
                    modelPresence: .init(
                        parakeet: health.parakeet,
                        diarization: health.diarization,
                        vad: health.vad
                    ),
                    settings: settingsSnapshot,
                    paths: .init(
                        appSupport: paths.appSupport.path,
                        recordings: paths.recordings.path,
                        models: paths.models.path,
                        logs: paths.logs.path,
                        vault: vaultPath
                    )
                )
                try report.encoded().write(
                    to: staging.appendingPathComponent("diagnostics.json"),
                    options: .atomic
                )
                _ = try? DiagnosticsReport.copyRedactedLogs(
                    from: paths.logs,
                    to: staging.appendingPathComponent("Logs", isDirectory: true),
                    fileManager: fileManager
                )

                let crashDirectory = fileManager.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
                if let files = try? fileManager.contentsOfDirectory(
                    at: crashDirectory,
                    includingPropertiesForKeys: nil
                ) {
                    let matching = files.filter {
                        $0.lastPathComponent.lowercased().hasPrefix("meetsummary")
                    }
                    if !matching.isEmpty {
                        let crashDest = staging.appendingPathComponent(
                            "CrashReports",
                            isDirectory: true
                        )
                        try? fileManager.createDirectory(
                            at: crashDest,
                            withIntermediateDirectories: true
                        )
                        for file in matching {
                            try? fileManager.copyItem(
                                at: file,
                                to: crashDest.appendingPathComponent(file.lastPathComponent)
                            )
                        }
                    }
                }

                try await DiagnosticsReport.archiveDirectory(staging, to: destination)
            }.value

            exportURL = destination
            NSWorkspace.shared.activateFileViewerSelecting([destination])
            Log.info(.app, "exported diagnostics")
        } catch {
            errorMessage = "Could not export diagnostics: \(error.localizedDescription)"
        }
    }

    func exportLogs() async {
        let panel = NSSavePanel()
        panel.title = "Export MeetSummary logs"
        panel.nameFieldStringValue = "MeetSummary-Logs-"
            + Date.now.formatted(.iso8601.year().month().day())
            + ".zip"
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        let logs = config.paths.logs
        guard FileManager.default.fileExists(atPath: logs.path) else {
            errorMessage = "No logs directory exists yet."
            return
        }

        do {
            try await Task.detached(priority: .userInitiated) {
                let fileManager = FileManager.default
                let staging = fileManager.temporaryDirectory.appendingPathComponent(
                    "MeetSummaryLogs-\(UUID().uuidString)",
                    isDirectory: true
                )
                defer { try? fileManager.removeItem(at: staging) }

                let logsFolder = staging.appendingPathComponent("Logs", isDirectory: true)
                let copied = try DiagnosticsReport.copyRedactedLogs(
                    from: logs,
                    to: logsFolder,
                    fileManager: fileManager
                )
                guard copied > 0 else {
                    throw DiagnosticsExportError.archiveFailed("No MeetSummary log files found.")
                }
                try await DiagnosticsReport.archiveDirectory(logsFolder, to: destination)
            }.value

            exportURL = destination
            NSWorkspace.shared.activateFileViewerSelecting([destination])
            Log.info(.app, "exported logs")
        } catch {
            errorMessage = "Could not export logs: \(error.localizedDescription)"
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
        let diarization: DiarizationOutcome
        do {
            let transcription = try await TranscriptionService(paths: config.paths).transcribe(
                meeting: meeting,
                tracks: Set(TrackKind.allCases),
                force: false,
                retainAudioTracks: [.system],
                progress: progress
            )
            try Task.checkCancellation()
            try? library.refresh(meeting: meeting)

            queue.update(stage: "Diarizing…", progress: 0.5)
            Log.info(.app, "processing meeting \(meetingID.uuidString): diarization")
            diarization = try await DiarizationService(paths: config.paths).diarize(
                meeting: meeting,
                transcript: transcription.transcript,
                options: DiarizationOptions(),
                preloadedAudio: transcription.retainedAudio,
                progress: progress
            )
        }
        try Task.checkCancellation()
        try? library.refresh(meeting: meeting)

        var workingMeeting = meeting
        if settings.deleteAudioAfterTranscription {
            do {
                let deletion = try MeetingAudioDeletion.deleteAudio(meeting: workingMeeting)
                workingMeeting = deletion.meeting
                try? library.refresh(meeting: workingMeeting)
                Log.info(
                    .app,
                    "deleted \(deletion.deletedFiles.count) audio file(s) after diarization"
                )
            } catch {
                Log.error(.app, "audio deletion failed: \(error.localizedDescription)")
            }
        }

        queue.update(stage: "Preparing summary…", progress: 0.7)
        let llmConfig = settings.llmConfig(base: config.llm)
        let client = LLMClient(config: llmConfig)
        var health = await client.health()
        var startedByApp = false

        do {
            if !health.isUp, settings.autoStartLLM {
                Log.info(.llm, "starting local llm for app processing")
                try llmServer.start(config: llmConfig, logsDirectory: config.paths.logs)
                startedByApp = true
                health = await llmServer.waitForHealth(config: llmConfig, timeout: 120)
            }
            try Task.checkCancellation()
            guard health.isUp else {
                throw ProcessingError.llmUnavailable(
                    llmConfig.modelsURL.absoluteString,
                    health.reason ?? "not reachable"
                )
            }

            queue.update(stage: "Summarizing…", progress: 0.82)
            let speakers = try? SpeakerStore.load(
                from: URL(fileURLWithPath: workingMeeting.directory, isDirectory: true)
            )
            let summaryOptions = SummaryOptions.forContextSize(llmConfig.contextSize)
            let summaryResult = try await SummaryService(client: client).summarize(
                meeting: workingMeeting,
                transcript: diarization.transcript,
                speakers: speakers,
                options: summaryOptions,
                progress: progress
            )
            try Task.checkCancellation()

            let directory = URL(fileURLWithPath: workingMeeting.directory, isDirectory: true)
            try SummaryStore.write(summaryResult.summary, to: directory)
            try MeetingExportService.writeNotes(meeting: workingMeeting, library: library)
            queue.update(stage: "Refreshing library…", progress: 0.98)
            try library.syncFromDisk(recordingsDirectory: config.paths.recordings)
            reloadMeetings(syncFromDisk: false)
            Log.info(
                .app,
                "processing finished: \(summaryResult.usage.requests) requests, "
                    + "\(summaryResult.usage.completionTokens) tokens"
            )
            if startedByApp {
                await llmServer.stopAsync()
            }
        } catch {
            if startedByApp {
                await llmServer.stopAsync()
            }
            throw error
        }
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
