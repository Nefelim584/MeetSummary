import Foundation
@testable import MeetingCore
import Testing

@Suite("Meeting processing pipeline")
struct MeetingProcessingPipelineTests {
    @Test func llmSessionManagerReusesRunningServerWithoutStartingOrStopping() async throws {
        let state = SessionSpy()
        let manager = LLMSessionManager(
            checkHealth: { _ in
                state.record("health")
                return .up(models: ["qwen"])
            },
            startServer: { _, _ in state.record("start") },
            waitForHealth: { _, _ in
                state.record("wait")
                return .up(models: ["qwen"])
            },
            stopServer: { state.record("stop") }
        )

        let value = try await manager.withSession(
            config: Self.testLLMConfig,
            logsDirectory: FileManager.default.temporaryDirectory,
            autoStart: true
        ) { session in
            #expect(session.health.isUp)
            #expect(!session.startedTemporarily)
            return "ok"
        }

        #expect(value == "ok")
        #expect(state.events() == ["health"])
    }

    @Test(arguments: ["https://gpu.example/v1", "http://127.0.0.1:11434/v1"])
    func externalProvidersNeverLaunchLocalServerEvenWhenDiscoveryFails(_ endpoint: String) async throws {
        let config = try Self.testLLMConfig.configured(
            profile: LLMProviderProfile(kind: .openAICompatible, baseURL: endpoint, modelID: "external"),
            allowRemote: true
        )
        let state = SessionSpy()
        let manager = LLMSessionManager(
            checkHealth: { _ in
                state.record("discovery")
                return .down(reason: "HTTP 403")
            },
            startServer: { _, _ in state.record("start") },
            waitForHealth: { _, _ in
                state.record("wait")
                return .up(models: ["local"])
            },
            stopServer: { state.record("stop") }
        )
        let logs = FileManager.default.temporaryDirectory
        let session = try await manager.withSession(config: config, logsDirectory: logs, autoStart: true) { $0 }
        #expect(!session.startedTemporarily)
        #expect(session.health == .down(reason: "HTTP 403"))

        // A completion-only key must work even when the provider forbids discovery.
        try await manager.withSummarySession(config: config, logsDirectory: logs, autoStart: true) {
            state.record("completion")
        }
        #expect(state.events() == ["discovery", "completion"])
    }

    @Test func llmSessionManagerStopsTemporaryServerOnSuccessAndError() async throws {
        let state = SessionSpy()
        let manager = LLMSessionManager(
            checkHealth: { _ in
                state.record("health")
                return .down(reason: "connection refused")
            },
            startServer: { _, _ in state.record("start") },
            waitForHealth: { _, _ in
                state.record("wait")
                return .up(models: ["qwen"])
            },
            stopServer: { state.record("stop") }
        )

        // 1. Success path stops temporary server.
        _ = try await manager.withSession(
            config: Self.testLLMConfig,
            logsDirectory: FileManager.default.temporaryDirectory,
            autoStart: true
        ) { session in
            #expect(session.startedTemporarily)
            state.record("op")
        }
        #expect(state.events() == ["health", "start", "wait", "op", "stop"])

        // 2. Throwing operation still stops temporary server.
        state.reset()
        struct Boom: Error {}
        do {
            _ = try await manager.withSession(
                config: Self.testLLMConfig,
                logsDirectory: FileManager.default.temporaryDirectory,
                autoStart: true
            ) { _ in
                state.record("op-fail")
                throw Boom()
            }
            Issue.record("expected Boom")
        } catch is Boom {
            // expected
        }
        #expect(state.events() == ["health", "start", "wait", "op-fail", "stop"])
    }

    @Test func pipelineRunsAllStagesMonotonicallyAndWritesNotes() async throws {
        let fixture = try Phase4Fixture()
        defer { fixture.cleanup() }

        let sessionSpy = SessionSpy()
        let sessionManager = LLMSessionManager(
            checkHealth: { _ in
                sessionSpy.record("health")
                return .down(reason: "stopped")
            },
            startServer: { _, _ in sessionSpy.record("start") },
            waitForHealth: { _, _ in
                sessionSpy.record("wait")
                return .up(models: ["qwen3.5-4b"])
            },
            stopServer: { sessionSpy.record("stop") }
        )

        let audioPassedToDiarize = AudioReuseSpy()
        let deps = MeetingProcessingDependencies(
            transcribe: { meeting, _, _, retainAudio, progress in
                progress("System audio: chunk 1/4")
                progress("System audio: chunk 4/4")
                let retained: [TrackKind: [Float]] = retainAudio.contains(.system)
                    ? [.system: [0.1, 0.2, 0.3]]
                    : [:]
                return TranscriptionResult(
                    transcript: fixture.transcript,
                    transcriptURL: fixture.meetingDirectory.appendingPathComponent("transcript.json"),
                    retainedAudio: retained
                )
            },
            diarize: { _, transcript, _, preloaded, progress in
                #expect(fixture.meeting.availableAudioTracks == [.mic, .system])
                audioPassedToDiarize.record(preloaded[.system]?.count ?? 0)
                progress("Diarizing System audio…")
                return DiarizationOutcome(
                    transcript: transcript,
                    registry: fixture.registry,
                    stats: [],
                    modelLoadSeconds: 0.1,
                    processingSeconds: 0.1
                )
            },
            summarize: { meeting, _, _, _, _, progress in
                // Check disk using the original metadata, not the audioDeleted flag.
                #expect(fixture.meeting.availableAudioTracks.isEmpty)
                let persisted = try MeetingMetadataStore.load(from: fixture.meetingDirectory)
                #expect(persisted.audioDeletedAt != nil)
                progress("Summarizing chunk 1/2")
                progress("Summarizing chunk 2/2")
                let summary = MeetingSummary(
                    meetingID: meeting.id,
                    meetingTitle: meeting.title,
                    generatedAt: Phase4Fixture.generatedAt,
                    model: "qwen3.5-4b",
                    promptVersion: "v1",
                    summary: "Pipeline summary.",
                    decisions: ["Decision A"],
                    actionItems: [],
                    openQuestions: []
                )
                return SummaryRunResult(
                    summary: summary,
                    plan: SummaryPlan(
                        turns: [],
                        chunks: [],
                        estimatedTokens: 100
                    ),
                    usage: SummaryUsage(requests: 1, completionTokens: 40, totalElapsedSeconds: 0.5)
                )
            }
        )

        let progressBox = ProgressRecorder()
        let pipeline = MeetingProcessingPipeline(
            paths: fixture.paths,
            llmSession: sessionManager,
            dependencies: deps
        )

        let outcome = try await pipeline.process(
            meetingID: fixture.meeting.id,
            library: fixture.library,
            options: MeetingProcessingOptions(
                llmConfig: Self.testLLMConfig,
                autoStartLLM: true
            )
        ) { update in
            progressBox.append(update)
        }

        // Verify monotonic non-decreasing progress across all stages from <=0.1 to 1.0.
        let updates = progressBox.snapshot()
        #expect(updates.count >= 6)
        #expect(updates.first?.fraction == 0.05)
        #expect(updates.last?.fraction == 1.0)
        for index in 1..<updates.count {
            #expect(updates[index].fraction >= updates[index - 1].fraction)
        }

        // Verify resampled audio passed to diarization, audio deleted, summary & notes written,
        // library status updated to "summarized" (not "exported"), and temporary LLM stopped.
        #expect(audioPassedToDiarize.sampleCount == 3)
        #expect(outcome.deletedAudioCount == 2)
        #expect(FileManager.default.fileExists(atPath: outcome.notesURL.path))
        #expect(SummaryStore.loadIfPresent(from: fixture.meetingDirectory)?.summary == "Pipeline summary.")
        let refreshed = try #require(try fixture.library.meeting(id: fixture.meeting.id))
        #expect(refreshed.processingStatus == "summarized")
        #expect(sessionSpy.events() == ["health", "start", "wait", "stop"])

        // Simulate retry after losing the summary. Only the persisted transcript remains.
        try FileManager.default.removeItem(
            at: fixture.meetingDirectory.appendingPathComponent(SummaryStore.fileName)
        )
        let retry = try await pipeline.process(
            meetingID: fixture.meeting.id, library: fixture.library,
            options: MeetingProcessingOptions(llmConfig: Self.testLLMConfig)
        )
        #expect(retry.deletedAudioCount == 0)
        #expect(retry.transcript == fixture.transcript)
        #expect(SummaryStore.loadIfPresent(from: fixture.meetingDirectory)?.summary == "Pipeline summary.")
    }

    @Test func failedDiarizationLeavesBothTracksForRetry() async throws {
        let fixture = try Phase4Fixture()
        defer { fixture.cleanup() }
        var meeting = fixture.meeting
        meeting.audioRetention = .ephemeral
        try MeetingMetadataStore.write(meeting, to: fixture.meetingDirectory)
        struct DiarizationFailure: Error {}
        let deps = MeetingProcessingDependencies(
            transcribe: { _, _, _, _, _ in
                TranscriptionResult(
                    transcript: fixture.transcript,
                    transcriptURL: fixture.meetingDirectory.appendingPathComponent(TranscriptStore.fileName)
                )
            },
            diarize: { _, _, _, _, _ in throw DiarizationFailure() },
            summarize: { _, _, _, _, _, _ in
                Issue.record("Summary must not run after diarization fails")
                throw DiarizationFailure()
            }
        )
        let pipeline = MeetingProcessingPipeline(paths: fixture.paths, dependencies: deps)
        await #expect(throws: DiarizationFailure.self) {
            _ = try await pipeline.process(
                meetingID: fixture.meeting.id, library: fixture.library,
                options: MeetingProcessingOptions(llmConfig: Self.testLLMConfig)
            )
        }
        let saved = try MeetingMetadataStore.load(from: fixture.meetingDirectory)
        #expect(saved.audioDeletedAt == nil)
        #expect(saved.availableAudioTracks == [.mic, .system])
    }

    private static let testLLMConfig = LLMConfig(
        executable: URL(fileURLWithPath: "/bin/echo"),
        modelPath: URL(fileURLWithPath: "/tmp/test-model.gguf")
    )
}

private final class SessionSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []

    func record(_ event: String) { lock.withLock { log.append(event) } }
    func reset() { lock.withLock { log.removeAll() } }
    func events() -> [String] { lock.withLock { log } }
}

private final class AudioReuseSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func record(_ value: Int) { lock.withLock { count = value } }
    var sampleCount: Int { lock.withLock { count } }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ProcessingProgress] = []

    func append(_ item: ProcessingProgress) { lock.withLock { items.append(item) } }
    func snapshot() -> [ProcessingProgress] { lock.withLock { items } }
}
