import Foundation
@testable import MeetingCore
import Testing

@Suite("Transcription service")
struct TranscriptionServiceTests {
    @Test func mapsTimestampsAndCaches() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let meeting = try makeMeeting(root: root, audio: "audio-v1")
        let engine = FakeEngine()
        let service = makeService(
            root: root,
            engine: engine,
            segments: [
                SpeechSegment(startTime: 0, endTime: 8),
                SpeechSegment(startTime: 7.9, endTime: 20),
                SpeechSegment(startTime: 19.9, endTime: 30),
            ]
        )

        let first = try await service.transcribe(
            meeting: meeting,
            tracks: [.mic],
            force: false
        )
        let track = try #require(first.transcript.track(.mic))
        #expect(track.segments.count == 3)
        #expect(track.segments.flatMap(\.words).count == 6)
        #expect(track.segments[0].words[0].startTime == 2.5)
        #expect(track.segments[0].text == "hello world")
        #expect(track.startOffsetSeconds == 2.0)
        #expect(track.metadata.chunkCount == 3)
        #expect(engine.callCount == 3)
        #expect(first.transcript.metrics.cacheMisses == 1)
        #expect(first.transcript.metrics.cacheHits == 0)

        let second = try await service.transcribe(
            meeting: meeting,
            tracks: [.mic]
        )
        #expect(engine.callCount == 3)
        #expect(second.transcript.track(.mic)?.cached == true)
        #expect(second.transcript.metrics.cacheHits == 1)
        #expect(second.transcript.metrics.cacheMisses == 0)

        try Data("audio-v2".utf8).write(to: meetingAudioURL(meeting))
        let third = try await service.transcribe(
            meeting: meeting,
            tracks: [.mic]
        )
        #expect(engine.callCount == 6)
        #expect(third.transcript.track(.mic)?.cached == false)
        #expect(third.transcript.metrics.cacheHits == 0)
        #expect(third.transcript.metrics.cacheMisses == 1)
    }

    @Test func ephemeralAudioBypassesPriorCacheAndExpiredTextIsNotReused() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var meeting = try makeMeeting(root: root, audio: "same input")
        meeting.audioRetention = .keep
        let engine = FakeEngine()
        let service = makeService(
            root: root, engine: engine, segments: [SpeechSegment(startTime: 0, endTime: 10)]
        )
        let first = try await service.transcribe(meeting: meeting, tracks: [.mic])
        var stale = first.transcript
        stale.generatedAt = Date(timeIntervalSince1970: 1)
        try TranscriptStore.write(stale, to: meeting.resolvedDirectory())
        let refreshed = try await service.transcribe(meeting: meeting, tracks: [.mic])
        #expect(refreshed.transcript.metrics.cacheMisses == 1)

        meeting.audioRetention = .ephemeral
        _ = try await service.transcribe(meeting: meeting, tracks: [.mic])
        meeting.audioRetention = .keep
        _ = try await service.transcribe(meeting: meeting, tracks: [.mic])
        #expect(engine.callCount == 4)
    }

    @Test func forceBypassesCache() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let meeting = try makeMeeting(root: root, audio: "audio-v1")
        let engine = FakeEngine()
        let service = makeService(
            root: root,
            engine: engine,
            segments: [SpeechSegment(startTime: 0, endTime: 10)]
        )

        _ = try await service.transcribe(meeting: meeting, tracks: [.mic])
        #expect(engine.callCount == 1)

        _ = try await service.transcribe(meeting: meeting, tracks: [.mic], force: true)
        #expect(engine.callCount == 2)
    }

    @Test func emptyVADProducesNoSpeechWarning() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let meeting = try makeMeeting(root: root, audio: "audio-v1")
        let engine = FakeEngine()
        let service = makeService(root: root, engine: engine, segments: [])

        let result = try await service.transcribe(meeting: meeting, tracks: [.mic])
        let track = try #require(result.transcript.track(.mic))
        #expect(track.segments.isEmpty)
        #expect(track.warnings.contains { $0.kind == .noSpeech })
        #expect(engine.callCount == 0)
    }

    @Test func unloadsModelsWhenAllChunksFail() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let meeting = try makeMeeting(root: root, audio: "audio-fail")
        let engine = FakeEngine()
        engine.transcribeError = ASREngineError.transcriptionFailed("boom")
        let service = makeService(
            root: root,
            engine: engine,
            segments: [SpeechSegment(startTime: 0, endTime: 5)]
        )

        do {
            _ = try await service.transcribe(meeting: meeting, tracks: [.mic])
            Issue.record("expected allChunksFailed")
        } catch let error as TranscriptionError {
            if case .allChunksFailed = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        }
        #expect(engine.unloadCount == 1)
        #expect(await service.hasLoadedResources == false)
    }

    @Test func unloadsEngineWhenLoadModelsFails() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let meeting = try makeMeeting(root: root, audio: "audio-load-fail")
        let engine = FakeEngine()
        engine.loadError = ASREngineError.loadFailed("missing weight")
        let service = makeService(
            root: root,
            engine: engine,
            segments: [SpeechSegment(startTime: 0, endTime: 5)]
        )

        do {
            _ = try await service.transcribe(meeting: meeting, tracks: [.mic])
            Issue.record("expected loadFailed")
        } catch is ASREngineError {
            // expected
        }
        #expect(engine.unloadCount == 1)
        #expect(await service.hasLoadedResources == false)
    }

    @Test func cancelsMidChunkLoopAndUnloadsModels() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let meeting = try makeMeeting(root: root, audio: "audio-cancel")
        let engine = FakeEngine()
        let service = makeService(
            root: root,
            engine: engine,
            segments: (0..<5).map { idx in
                SpeechSegment(startTime: Double(idx * 4), endTime: Double(idx * 4 + 3))
            }
        )

        let task = Task {
            try await service.transcribe(meeting: meeting, tracks: [.mic])
        }
        engine.onChunkStarted = { _ in
            task.cancel()
        }

        do {
            _ = try await task.value
            Issue.record("expected CancellationError")
        } catch is CancellationError {
            // expected
        }

        #expect(engine.callCount == 1)
        #expect(engine.unloadCount == 1)
        #expect(await service.hasLoadedResources == false)
    }

    private func makeService(
        root: URL,
        engine: FakeEngine,
        segments: [SpeechSegment]
    ) -> TranscriptionService {
        let dependencies = TranscriptionDependencies(
            makeEngine: { engine },
            makeSegmenter: { FakeSegmenter(segmentsValue: segments) },
            convertAudio: { _ in
                [Float](repeating: 0, count: 30 * ASRModelInfo.sampleRate)
            },
            modelDirectory: root.appendingPathComponent("Models", isDirectory: true)
        )
        return TranscriptionService(dependencies: dependencies)
    }

    private func makeMeeting(root: URL, audio: String) throws -> MeetingMetadata {
        let id = UUID()
        let directory = root
            .appendingPathComponent("Recordings", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(audio.utf8).write(to: directory.appendingPathComponent("mic.wav"))
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        return MeetingMetadata(
            id: id,
            title: "Fake meeting",
            createdAt: date,
            updatedAt: date,
            macOSVersion: "26.7.3",
            status: .finished,
            durationSeconds: 30,
            directory: directory.path,
            tracks: [
                AudioTrackMetadata(
                    kind: .mic,
                    fileName: "mic.wav",
                    sampleRate: 48_000,
                    channelCount: 1,
                    durationSeconds: 30,
                    firstHostTime: 1_000,
                    startOffsetSeconds: 2
                ),
            ]
        )
    }

    private func meetingAudioURL(_ meeting: MeetingMetadata) -> URL {
        URL(fileURLWithPath: meeting.directory, isDirectory: true)
            .appendingPathComponent("mic.wav")
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryServiceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private final class FakeEngine: ASREngine, @unchecked Sendable {
    nonisolated let descriptor = ASREngineDescriptor(
        engine: "fake-asr",
        modelVersion: "test",
        modelPath: "/tmp/fake-models",
        sampleRate: 16_000
    )

    private let lock = NSLock()
    private var calls = 0
    private var unloads = 0
    var loadError: Error?
    var transcribeError: Error?
    var onChunkStarted: (@Sendable (Int) -> Void)?

    var callCount: Int {
        lock.withLock { calls }
    }

    var unloadCount: Int {
        lock.withLock { unloads }
    }

    func loadModels(progress: @escaping @Sendable (String) -> Void) async throws {
        if let loadError {
            throw loadError
        }
    }

    func transcribe(samples: [Float], source: TrackKind) async throws -> ASRChunkResult {
        let count = lock.withLock { () -> Int in
            calls += 1
            return calls
        }
        onChunkStarted?(count)
        if let transcribeError {
            throw transcribeError
        }
        return ASRChunkResult(
            text: "hello world",
            tokens: [
                ASRToken(text: " hello", startTime: 0.5, endTime: 1.0, confidence: 0.9),
                ASRToken(text: " world", startTime: 1.2, endTime: 1.6, confidence: 0.8),
            ],
            confidence: 0.85,
            processingTime: 0.01,
            audioDuration: Double(samples.count) / 16_000
        )
    }

    func unload() async {
        lock.withLock { unloads += 1 }
    }
}

private struct FakeSegmenter: SpeechSegmenting {
    let segmentsValue: [SpeechSegment]

    func segments(
        in samples: [Float],
        config: SpeechSegmentationConfig
    ) async throws -> [SpeechSegment] {
        segmentsValue
    }
}
