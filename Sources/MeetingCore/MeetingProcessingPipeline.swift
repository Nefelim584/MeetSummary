import Foundation

// MARK: - LLM Session Manager

public struct LLMSessionState: Sendable, Equatable {
    public var health: LLMHealth
    public var startedTemporarily: Bool

    public init(health: LLMHealth, startedTemporarily: Bool) {
        self.health = health
        self.startedTemporarily = startedTemporarily
    }
}

public enum LLMSessionError: Error, LocalizedError, Sendable {
    case unavailable(endpoint: String, reason: String, launchCommand: String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let endpoint, let reason, let launchCommand):
            return "Local LLM is not reachable at \(endpoint): \(reason). "
                + "Start it in Settings or run: \(launchCommand)"
        }
    }
}

/// Manages checking, conditionally starting, waiting for, and deterministically stopping
/// a temporary local `llama-server` across both the SwiftUI app and CLI commands.
public final class LLMSessionManager: @unchecked Sendable {
    public typealias HealthCheck = @Sendable (LLMConfig) async -> LLMHealth
    public typealias StartHandler = @Sendable (LLMConfig, URL) throws -> Void
    public typealias WaitHandler = @Sendable (LLMConfig, TimeInterval) async -> LLMHealth
    public typealias StopHandler = @Sendable () async -> Void
    public typealias ImmediateTerminateHandler = @Sendable () -> Void

    private let checkHealth: HealthCheck
    private let startServer: StartHandler
    private let waitForHealth: WaitHandler
    private let stopServer: StopHandler
    private let immediateTerminate: ImmediateTerminateHandler

    public convenience init(controller: LLMServerController = LLMServerController()) {
        self.init(
            checkHealth: { config in
                await LLMClient(config: config).health()
            },
            startServer: { config, logsDirectory in
                try controller.start(config: config, logsDirectory: logsDirectory)
            },
            waitForHealth: { config, timeout in
                await controller.waitForHealth(config: config, timeout: timeout)
            },
            stopServer: {
                await controller.stopAsync()
            },
            immediateTerminate: {
                controller.terminateImmediately()
            }
        )
    }

    public init(
        checkHealth: @escaping HealthCheck,
        startServer: @escaping StartHandler,
        waitForHealth: @escaping WaitHandler,
        stopServer: @escaping StopHandler,
        immediateTerminate: @escaping ImmediateTerminateHandler = {}
    ) {
        self.checkHealth = checkHealth
        self.startServer = startServer
        self.waitForHealth = waitForHealth
        self.stopServer = stopServer
        self.immediateTerminate = immediateTerminate
    }

    /// Synchronous emergency teardown for `applicationWillTerminate`.
    public func terminateImmediately() {
        immediateTerminate()
    }

    /// External services may support completions without granting model-list access.
    public func withSummarySession<T: Sendable>(
        config: LLMConfig, logsDirectory: URL, autoStart: Bool,
        onStarting: (@Sendable () -> Void)? = nil,
        operation: () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        guard config.isManaged else { return try await operation() }
        return try await withSession(
            config: config, logsDirectory: logsDirectory, autoStart: autoStart, onStarting: onStarting
        ) { session in
            guard session.health.isUp else {
                throw LLMSessionError.unavailable(
                    endpoint: config.modelsURL.absoluteString,
                    reason: session.health.reason ?? "not reachable",
                    launchCommand: config.launchCommand
                )
            }
            return try await operation()
        }
    }

    /// Ensures the local LLM endpoint is reachable (starting a temporary server when
    /// `autoStart` is true), runs `operation`, and guarantees async shutdown of any
    /// temporarily started server on return, error, or cancellation.
    public func withSession<T: Sendable>(
        config: LLMConfig,
        logsDirectory: URL,
        autoStart: Bool,
        startupTimeout: TimeInterval = 120,
        onStarting: (@Sendable () -> Void)? = nil,
        operation: (LLMSessionState) async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        var health = await checkHealth(config)
        var startedTemporarily = false

        do {
            if !health.isUp, autoStart, config.isManaged {
                try Task.checkCancellation()
                onStarting?()
                try startServer(config, logsDirectory)
                startedTemporarily = true
                health = await waitForHealth(config, startupTimeout)
            }
            try Task.checkCancellation()
            let state = LLMSessionState(
                health: health,
                startedTemporarily: startedTemporarily
            )
            let result = try await operation(state)
            if startedTemporarily {
                await stopServer()
            }
            return result
        } catch {
            if startedTemporarily {
                await stopServer()
            }
            throw error
        }
    }
}

// MARK: - Meeting Processing Pipeline

public struct ProcessingProgress: Sendable, Equatable {
    public var stage: String
    public var fraction: Double

    public init(stage: String, fraction: Double) {
        self.stage = stage
        self.fraction = min(max(fraction, 0), 1)
    }
}

public struct MeetingProcessingOptions: Sendable {
    public var llmConfig: LLMConfig
    public var autoStartLLM: Bool
    public var audioRetention: AudioRetentionPolicy
    public var diarizationOptions: DiarizationOptions
    public var forceTranscription: Bool

    public init(
        llmConfig: LLMConfig,
        autoStartLLM: Bool = true,
        audioRetention: AudioRetentionPolicy = .ephemeral,
        diarizationOptions: DiarizationOptions = DiarizationOptions(),
        forceTranscription: Bool = false
    ) {
        self.llmConfig = llmConfig
        self.autoStartLLM = autoStartLLM
        self.audioRetention = audioRetention
        self.diarizationOptions = diarizationOptions
        self.forceTranscription = forceTranscription
    }
}

public struct MeetingProcessingOutcome: Sendable {
    public var meeting: MeetingMetadata
    public var transcript: Transcript
    public var summary: MeetingSummary
    public var summaryUsage: SummaryUsage
    public var deletedAudioCount: Int
    public var notesURL: URL

    public init(
        meeting: MeetingMetadata,
        transcript: Transcript,
        summary: MeetingSummary,
        summaryUsage: SummaryUsage,
        deletedAudioCount: Int,
        notesURL: URL
    ) {
        self.meeting = meeting
        self.transcript = transcript
        self.summary = summary
        self.summaryUsage = summaryUsage
        self.deletedAudioCount = deletedAudioCount
        self.notesURL = notesURL
    }
}

public struct MeetingProcessingDependencies: Sendable {
    public var transcribe: @Sendable (
        MeetingMetadata,
        Set<TrackKind>,
        Bool,
        Set<TrackKind>,
        @escaping @Sendable (String) -> Void
    ) async throws -> TranscriptionResult

    public var diarize: @Sendable (
        MeetingMetadata,
        Transcript,
        DiarizationOptions,
        [TrackKind: [Float]],
        @escaping @Sendable (String) -> Void
    ) async throws -> DiarizationOutcome

    public var summarize: @Sendable (
        MeetingMetadata,
        Transcript,
        SpeakerRegistry?,
        LLMConfig,
        SummaryOptions,
        @escaping @Sendable (String) -> Void
    ) async throws -> SummaryRunResult

    public init(
        transcribe: @escaping @Sendable (
            MeetingMetadata,
            Set<TrackKind>,
            Bool,
            Set<TrackKind>,
            @escaping @Sendable (String) -> Void
        ) async throws -> TranscriptionResult,
        diarize: @escaping @Sendable (
            MeetingMetadata,
            Transcript,
            DiarizationOptions,
            [TrackKind: [Float]],
            @escaping @Sendable (String) -> Void
        ) async throws -> DiarizationOutcome,
        summarize: @escaping @Sendable (
            MeetingMetadata,
            Transcript,
            SpeakerRegistry?,
            LLMConfig,
            SummaryOptions,
            @escaping @Sendable (String) -> Void
        ) async throws -> SummaryRunResult
    ) {
        self.transcribe = transcribe
        self.diarize = diarize
        self.summarize = summarize
    }

    public static func live(paths: Paths) -> MeetingProcessingDependencies {
        MeetingProcessingDependencies(
            transcribe: { meeting, tracks, force, retainAudio, progress in
                try await TranscriptionService(paths: paths).transcribe(
                    meeting: meeting,
                    tracks: tracks,
                    force: force,
                    retainAudioTracks: retainAudio,
                    progress: progress
                )
            },
            diarize: { meeting, transcript, options, preloadedAudio, progress in
                try await DiarizationService(paths: paths).diarize(
                    meeting: meeting,
                    transcript: transcript,
                    options: options,
                    preloadedAudio: preloadedAudio,
                    progress: progress
                )
            },
            summarize: { meeting, transcript, speakers, llmConfig, options, progress in
                let client = LLMClient(config: llmConfig)
                return try await SummaryService(client: client).summarize(
                    meeting: meeting,
                    transcript: transcript,
                    speakers: speakers,
                    options: options,
                    progress: progress
                )
            }
        )
    }
}

/// Shared end-to-end processing pipeline:
/// Transcribe (0.05–0.45) → Diarize (0.45–0.70) → optional audio deletion
/// → Summarize via `LLMSessionManager` (0.70–0.95) → writeNotes (0.95–1.0).
public struct MeetingProcessingPipeline: Sendable {
    private let paths: Paths
    private let dependencies: MeetingProcessingDependencies
    private let llmSession: LLMSessionManager

    public init(
        paths: Paths,
        llmSession: LLMSessionManager = LLMSessionManager(),
        dependencies: MeetingProcessingDependencies? = nil
    ) {
        self.paths = paths
        self.llmSession = llmSession
        self.dependencies = dependencies ?? .live(paths: paths)
    }

    public func process(
        meetingID: UUID,
        library: MeetingLibrary,
        options: MeetingProcessingOptions,
        onProgress: @escaping @Sendable (ProcessingProgress) -> Void = { _ in }
    ) async throws -> MeetingProcessingOutcome {
        try Task.checkCancellation()
        let directory = paths.recordings.appendingPathComponent(meetingID.uuidString, isDirectory: true)
        let lease = try MeetingAudioLease(directory: directory)
        defer { withExtendedLifetime(lease) {} }
        let meeting = try lease.loadForProcessing(fallback: options.audioRetention)
        let tracker = MonotonicProgressTracker(onProgress: onProgress)

        // Stage 1: Transcribe (0.05 -> 0.45) and Stage 2: Diarize (0.45 -> 0.70).
        // Scope retained 16 kHz PCM to the audio stages, before the LLM loads.
        let transcript: Transcript
        let workingMeeting: MeetingMetadata
        let deletedAudioCount: Int
        if !options.forceTranscription, meeting.availableAudioTracks.isEmpty,
           let saved = try? TranscriptStore.load(from: directory), saved.meetingID == meetingID {
            // Summary retry or an audio-free restore: never attempt to reopen deleted WAVs.
            transcript = saved
            workingMeeting = meeting
            deletedAudioCount = 0
        } else {
            tracker.emit(stage: "Transcribing…", fraction: 0.05)
            var retainTracks: Set<TrackKind> = []
            if !options.diarizationOptions.oneToOne {
                retainTracks.insert(.system)
                if options.diarizationOptions.diarizeMic {
                    retainTracks.insert(.mic)
                }
            }

            let transcription = try await dependencies.transcribe(
                meeting,
                Set(TrackKind.allCases),
                options.forceTranscription,
                retainTracks
            ) { message in
                tracker.emitSubProgress(message: message, lower: 0.08, upper: 0.43)
            }
            try Task.checkCancellation()
            try? library.refresh(meeting: meeting)

            tracker.emit(stage: "Diarizing…", fraction: 0.45)
            let diarization = try await dependencies.diarize(
                meeting,
                transcription.transcript,
                options.diarizationOptions,
                transcription.retainedAudio
            ) { message in
                tracker.emitSubProgress(message: message, lower: 0.48, upper: 0.68)
            }
            transcript = diarization.transcript
            let deletion = try lease.finishProcessing(meeting)
            workingMeeting = deletion.meeting
            deletedAudioCount = deletion.deletedFiles.count
            try library.refresh(meeting: workingMeeting)
        }
        try Task.checkCancellation()

        // Stage 4: Summarize via LLMSessionManager (0.70 -> 0.95).
        tracker.emit(stage: "Preparing summary…", fraction: 0.70)
        let summaryResult: SummaryRunResult = try await llmSession.withSummarySession(
            config: options.llmConfig,
            logsDirectory: paths.logs,
            autoStart: options.autoStartLLM,
            onStarting: {
                tracker.emit(stage: "Starting local LLM…", fraction: 0.73)
            }
        ) {
            tracker.emit(stage: "Summarizing…", fraction: 0.76)
            let directory = workingMeeting.resolvedDirectory()
            let speakers = try? SpeakerStore.load(from: directory)
            let summaryOptions = SummaryOptions.forContextSize(options.llmConfig.contextSize)
            return try await dependencies.summarize(
                workingMeeting,
                transcript,
                speakers,
                options.llmConfig,
                summaryOptions
            ) { message in
                tracker.emitSubProgress(message: message, lower: 0.78, upper: 0.94)
            }
        }
        try Task.checkCancellation()

        // Stage 5: Save summary and update notes + single-meeting library index (0.95 -> 1.0).
        tracker.emit(stage: "Writing notes…", fraction: 0.95)
        try SummaryStore.write(summaryResult.summary, to: directory)
        let notesURL = try MeetingExportService.writeNotes(
            meeting: workingMeeting,
            library: library
        )
        tracker.emit(stage: "Complete", fraction: 1.0)

        return MeetingProcessingOutcome(
            meeting: workingMeeting,
            transcript: transcript,
            summary: summaryResult.summary,
            summaryUsage: summaryResult.usage,
            deletedAudioCount: deletedAudioCount,
            notesURL: notesURL
        )
    }
}

private final class MonotonicProgressTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var highest: Double = 0
    private let onProgress: @Sendable (ProcessingProgress) -> Void

    init(onProgress: @escaping @Sendable (ProcessingProgress) -> Void) {
        self.onProgress = onProgress
    }

    func emit(stage: String, fraction: Double) {
        let clamped = lock.withLock { () -> Double in
            let next = max(highest, min(max(fraction, 0), 1))
            highest = next
            return next
        }
        onProgress(ProcessingProgress(stage: stage, fraction: clamped))
    }

    /// Maps textual stage updates (including `"chunk X/Y"` patterns) monotonically within `[lower, upper]`.
    func emitSubProgress(message: String, lower: Double, upper: Double) {
        let fraction: Double
        if let ratio = Self.parseFraction(from: message) {
            fraction = lower + (upper - lower) * ratio
        } else {
            let current = lock.withLock { highest }
            let step = (upper - lower) * 0.08
            fraction = min(upper, max(lower, current + step))
        }
        emit(stage: message, fraction: fraction)
    }

    private static func parseFraction(from message: String) -> Double? {
        // Matches patterns like "chunk 3/10" or "2/5".
        let tokens = message.split(whereSeparator: { $0.isWhitespace })
        for token in tokens {
            let parts = token.split(separator: "/")
            guard parts.count == 2,
                  let current = Double(parts[0]),
                  let total = Double(parts[1]),
                  total > 0,
                  current >= 0
            else { continue }
            return min(1, current / total)
        }
        return nil
    }
}
