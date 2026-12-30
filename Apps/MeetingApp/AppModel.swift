import AppKit
import Foundation
import MeetingAppCore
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
    @ObservationIgnored private let llmSession = LLMSessionManager()
    @ObservationIgnored private var approvedProvider: LLMProviderProfile?
    @ObservationIgnored private var reloadGeneration: UInt64 = 0

    var meetings: [LibraryMeeting] = []
    var selectedMeetingID: UUID? {
        didSet {
            UserDefaults.standard.set(selectedMeetingID?.uuidString, forKey: "selectedMeetingID")
        }
    }
    var errorMessage: String?
    var isExporting = false
    private(set) var isPurgingAudio = false
    private(set) var purgeStatus: String?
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
        let paths = config.paths
        let defaultLLMModelPath = config.llm.modelPath
        self.recording = RecordingViewModel(
            session: session,
            audioRetention: { settings.audioRetention },
            isLiveCaptionsEnabled: { settings.liveCaptionsEnabled },
            makeLiveService: {
                LiveCaptionService(dependencies: liveDependencies)
            },
            liveModelsAvailable: {
                ModelHealth.check(paths: paths, llmModelPath: defaultLLMModelPath).parakeet
            }
        )
        let library = try? MeetingLibrary(paths: config.paths)
        self.library = library
        let queue = ProcessingQueue()
        self.queue = queue
        let saved = UserDefaults.standard
            .string(forKey: "selectedMeetingID")
            .flatMap(UUID.init(uuidString:))
        self.selectedMeetingID = saved
        self.isOnboardingPresented = !settings.hasCompletedOnboarding

        queue.configure { [weak self] meetingID in
            guard let self else { return }
            try await self.process(meetingID: meetingID)
        }

        Task { [weak self] in
            repeat {
                await self?.purgeAudio(.expired)
                try? await Task.sleep(for: .seconds(3600))
            } while !Task.isCancelled && self != nil
        }
        Log.info(.app, "app model ready")
    }

    var selectedMeeting: LibraryMeeting? {
        guard let selectedMeetingID else { return nil }
        return meetings.first { $0.id == selectedMeetingID }
    }

    func effectiveConfig() throws -> AppConfig {
        let profile = settings.provider
        let credentials = profile.kind == .localManaged
            ? LLMCredentials() : try LLMKeyStore(profile: profile).load()
        let customPaths = Paths(
            appSupport: config.paths.appSupport,
            recordings: config.paths.recordings,
            models: config.paths.models,
            logs: config.paths.logs,
            vault: settings.vaultURL
        )
        return AppConfig(
            paths: customPaths,
            llm: try settings.llmConfig(base: config.llm).configured(
                profile: profile, credentials: credentials, allowRemote: true
            )
        )
    }

    func reloadMeetings() {
        reloadMeetings(syncFromDisk: true)
    }

    func refreshAfterMutation() {
        reloadMeetings(syncFromDisk: false)
    }

    private func reloadMeetings(syncFromDisk: Bool) {
        guard let library else {
            errorMessage = MeetingLibraryError.openFailed("meeting library unavailable").localizedDescription
            return
        }
        reloadGeneration &+= 1
        let activeGeneration = reloadGeneration
        let recordingsDirectory = config.paths.recordings

        Task {
            do {
                let fetched = try await Task.detached(priority: .userInitiated) {
                    if syncFromDisk {
                        try library.syncFromDisk(recordingsDirectory: recordingsDirectory)
                    }
                    return try library.meetings()
                }.value

                guard self.reloadGeneration == activeGeneration else { return }
                self.meetings = fetched
                if let selectedMeetingID, !fetched.contains(where: { $0.id == selectedMeetingID }) {
                    self.selectedMeetingID = fetched.first?.id
                } else if selectedMeetingID == nil {
                    self.selectedMeetingID = fetched.first?.id
                }
                self.dataVersion += 1
            } catch {
                guard self.reloadGeneration == activeGeneration else { return }
                self.errorMessage = error.localizedDescription
            }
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
        guard let id = queue.currentMeetingID else { return }
        let action = AppPlatformAdapter.confirmProcessingCancellation()
        guard action != .resume, queue.currentMeetingID == id else { return }
        let worker = queue.cancel()
        if action == .discard {
            Task {
                await worker?.value
                await purgeAudio(.meeting(id))
            }
        }
    }

    func purgeAllAudio() {
        guard !isPurgingAudio, !queue.isRunning, !recording.isBusy, !recording.isRecording,
              AppPlatformAdapter.confirm(
                title: "Permanently delete all meeting audio?",
                message: "Includes older recordings, kept audio and unprocessed meetings. "
                    + "Transcripts, summaries, notes and existing backups are not removed.",
                confirmButtonTitle: "Delete All Audio", style: .critical
              ) else { return }
        Task { await purgeAudio(.all) }
    }

    private func purgeAudio(_ scope: MeetingAudioPurgeService.Scope) async {
        guard let library else {
            errorMessage = "The meeting library is unavailable."
            return
        }
        isPurgingAudio = true
        defer { isPurgingAudio = false }
        let paths = config.paths
        do {
            let result = try await Task.detached(priority: .utility) {
                try MeetingAudioPurgeService.purge(paths: paths, library: library, scope: scope)
            }.value
            if case .all = scope {
                purgeStatus = "Deleted \(result.deletedFiles) files. Skipped \(result.busyMeetings) busy meetings."
            } else if case .meeting = scope, result.busyMeetings > 0 {
                errorMessage = "Audio is still in use and could not be discarded."
            }
        } catch {
            errorMessage = "Audio cleanup failed: \(error.localizedDescription)"
            purgeStatus = errorMessage
        }
        reloadMeetings()
    }

    func terminateLLMServerForExit() {
        llmSession.terminateImmediately()
    }

    func exportSelected() {
        guard let library, let selectedMeetingID else { return }
        let recordingsDirectory = config.paths.recordings
        let vaultURL = settings.vaultURL
        let deleteAudio = settings.deleteAudioAfterExport

        Task {
            isExporting = true
            defer { isExporting = false }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let meeting = try MeetingMetadataStore.load(
                        id: selectedMeetingID,
                        in: recordingsDirectory
                    )
                    return try MeetingExportService.export(
                        meeting: meeting,
                        library: library,
                        options: MeetingExportOptions(
                            vaultDirectory: vaultURL,
                            deleteAudio: deleteAudio
                        )
                    )
                }.value
                AppPlatformAdapter.revealInFinder(result.exportURL)
                reloadMeetings(syncFromDisk: false)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    @discardableResult
    func copySelectedMarkdown() -> Bool {
        guard let selectedMeetingID else { return false }
        errorMessage = nil
        do {
            let meeting = try MeetingMetadataStore.load(
                id: selectedMeetingID,
                in: config.paths.recordings
            )
            let notes = meeting.resolvedDirectory().appendingPathComponent("notes.md")
            let text = try String(contentsOf: notes, encoding: .utf8)
            AppPlatformAdapter.copyText(text)
            return true
        } catch {
            errorMessage = "Could not copy Markdown: \(error.localizedDescription)"
            return false
        }
    }

    func deleteAllMeetingData() {
        guard !queue.isRunning, !recording.isRecording, !recording.isBusy else {
            errorMessage = "Stop recording and wait for processing to finish first."
            return
        }
        guard let library else {
            errorMessage = "The meeting library is unavailable."
            return
        }

        let confirmed = AppPlatformAdapter.confirm(
            title: "Delete all meeting data?",
            message: "This removes recordings, transcripts, summaries, and local notes. "
                + "Settings, models, and Obsidian exports stay. This cannot be undone.",
            confirmButtonTitle: "Delete All",
            style: .critical
        )
        guard confirmed else { return }

        let currentMeetings = meetings
        let recordingsDirectory = config.paths.recordings
        let appSupport = config.paths.appSupport

        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    for meeting in currentMeetings {
                        try library.delete(
                            meetingID: meeting.id,
                            recordingsDirectory: recordingsDirectory,
                            deleteFiles: true
                        )
                    }
                    let fileManager = FileManager.default
                    if let contents = try? fileManager.contentsOfDirectory(
                        at: recordingsDirectory,
                        includingPropertiesForKeys: nil
                    ) {
                        for url in contents where url.hasDirectoryPath {
                            try? fileManager.removeItem(at: url)
                        }
                    }
                    try TranscriptionService.removeLegacyCache(appSupport: appSupport)
                }.value
                selectedMeetingID = nil
                reloadMeetings(syncFromDisk: false)
                Log.info(.app, "deleted all meeting data")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func copyAndOpenNotion() {
        guard copySelectedMarkdown() else { return }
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

        let confirmed = AppPlatformAdapter.confirm(
            title: "Upload this meeting to Notion?",
            message: "The title, summary, and transcript will be sent to notion.so. "
                + "The recording and local notes stay on this Mac.",
            confirmButtonTitle: "Upload",
            style: .informational
        )
        guard confirmed else { return }

        let recordingsDirectory = config.paths.recordings
        Task {
            isExporting = true
            defer { isExporting = false }
            do {
                let loaded = try await Task.detached(priority: .userInitiated) {
                    let meeting = try MeetingMetadataStore.load(
                        id: selectedMeetingID,
                        in: recordingsDirectory
                    )
                    let directory = meeting.resolvedDirectory()
                    let transcript = try? TranscriptStore.load(from: directory)
                    let summary = SummaryStore.loadIfPresent(from: directory)
                    let speakers = try? SpeakerStore.load(from: directory)
                    return (meeting, transcript, summary, speakers)
                }.value

                guard loaded.1 != nil || loaded.2 != nil else {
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
                    meeting: loaded.0,
                    summary: loaded.2,
                    transcript: loaded.1,
                    speakers: loaded.3
                )
                AppPlatformAdapter.openURL(result.url)
                Log.info(
                    .app,
                    "exported meeting \(loaded.0.id.uuidString) to Notion "
                        + "(\(result.blockCount) blocks)"
                )
            } catch {
                errorMessage = "Notion export failed: \(error.localizedDescription)"
            }
        }
    }

    private func notionToken() -> String? {
        if let token = NotionTokenStore.load(), !token.isEmpty {
            return token
        }
        if let env = ProcessInfo.processInfo.environment["MEETSUM_NOTION_TOKEN"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return env
        }
        return nil
    }

    private func openNotionApp() {
        if !AppPlatformAdapter.openNotion() {
            errorMessage = "Markdown copied to the clipboard, but Notion could not be opened."
        }
    }

    func exportDiagnostics() async {
        let defaultName = "MeetSummary-Diagnostics-"
            + Date.now.formatted(.iso8601.year().month().day())
            + ".zip"
        guard let destination = AppPlatformAdapter.chooseZipDestination(
            title: "Export MeetSummary diagnostics",
            defaultName: defaultName
        ) else { return }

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

            AppPlatformAdapter.revealInFinder(destination)
            Log.info(.app, "exported diagnostics")
        } catch {
            errorMessage = "Could not export diagnostics: \(error.localizedDescription)"
        }
    }

    func exportLogs() async {
        let defaultName = "MeetSummary-Logs-"
            + Date.now.formatted(.iso8601.year().month().day())
            + ".zip"
        guard let destination = AppPlatformAdapter.chooseZipDestination(
            title: "Export MeetSummary logs",
            defaultName: defaultName
        ) else { return }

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

            AppPlatformAdapter.revealInFinder(destination)
            Log.info(.app, "exported logs")
        } catch {
            errorMessage = "Could not export logs: \(error.localizedDescription)"
        }
    }

    func openLogs() {
        AppPlatformAdapter.openURL(config.paths.logs)
    }

    func openVault() {
        AppPlatformAdapter.openURL(settings.vaultURL)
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

        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "MeetSummary processing"
        )
        defer { ProcessInfo.processInfo.endActivity(activity) }

        let paths = config.paths
        let llm = try effectiveConfig().llm
        let profile = llm.profile
        if profile.isRemote, approvedProvider != profile {
            let warning = llm.baseURL.scheme == "http" ? "\nWARNING: HTTP is unencrypted." : ""
            guard AppPlatformAdapter.confirm(
                title: "External Data Transfer Confirmation",
                message: "Send the meeting title, speaker names, transcript text and intermediate notes "
                    + "to \(llm.baseURL.absoluteString) for summaries with \(profile.modelID)? "
                    + "Audio stays on this Mac. The provider may retain submitted text. "
                    + "This applies to this profile until you quit MeetSummary." + warning,
                confirmButtonTitle: "Allow text transfer"
            ) else { throw CancellationError() }
            approvedProvider = profile
        }
        let options = MeetingProcessingOptions(
            llmConfig: llm,
            autoStartLLM: settings.autoStartLLM,
            audioRetention: settings.audioRetention
        )
        let llmSession = self.llmSession
        let pipeline = MeetingProcessingPipeline(paths: paths, llmSession: llmSession)

        defer { reloadMeetings(syncFromDisk: false) }
        let outcome = try await pipeline.process(
            meetingID: meetingID, library: library, options: options
        ) { [weak self] update in
            guard !Task.isCancelled else { return }
            Task { @MainActor [weak self] in
                guard let self, self.queue.currentMeetingID == meetingID else { return }
                self.queue.update(stage: update.stage, progress: update.fraction)
                if update.stage == "Preparing summary…" { self.refreshAfterMutation() }
            }
        }
        Log.info(
            .app,
            "processing finished: \(outcome.summaryUsage.requests) requests, "
                + "\(outcome.summaryUsage.completionTokens) tokens"
        )
    }
}

enum ProcessingError: Error, LocalizedError {
    case libraryUnavailable

    var errorDescription: String? {
        switch self {
        case .libraryUnavailable:
            return "The meeting library is unavailable."
        }
    }
}
