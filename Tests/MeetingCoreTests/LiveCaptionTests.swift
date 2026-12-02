import Foundation
@testable import MeetingCore
import Testing

@Suite("Live captions")
struct LiveCaptionTests {
    @Test func bufferBoundsAndTimestamps() {
        var buffer = LiveAudioBuffer(sampleRate: 10, maxSamples: 5)
        #expect(buffer.append([1, 2, 3]) == 0)
        #expect(buffer.count == 3)
        #expect(buffer.startTime == 0)

        #expect(buffer.append([4, 5, 6, 7]) == 2)
        #expect(buffer.count == 5)
        #expect(buffer.startSampleIndex == 2)
        #expect(buffer.startTime == 0.2)
        #expect(buffer.droppedSamples == 2)
        #expect(buffer.peek(count: 3) == [3, 4, 5])

        buffer.discard(2)
        #expect(buffer.count == 3)
        #expect(buffer.startTime == 0.4)
        #expect(buffer.peek(count: 10) == nil)
    }

    @Test func mergesOverlappingChunks() {
        #expect(
            LiveTextMerger.merge(
                previous: "hello world how are you",
                next: "how are you today"
            ) == "today"
        )
        #expect(
            LiveTextMerger.merge(
                previous: "hello",
                next: "world"
            ) == "world"
        )
        #expect(
            LiveTextMerger.merge(
                previous: "Hello, world!",
                next: "world again"
            ) == "again"
        )
        #expect(
            LiveTextMerger.merge(
                previous: "same words",
                next: "same words"
            ).isEmpty
        )
    }

    @Test func serviceEmitsFinalAndVolatileSegments() async throws {
        let engine = MockASREngine(results: [
            chunkResult(text: "hello world"),
            chunkResult(text: "world again"),
        ])
        let service = makeService(engine: engine)
        let box = EventBox()
        let collector = Task {
            for await event in service.events {
                await box.append(event)
            }
        }

        await service.start()
        let samples = (0..<14_400).map { index in
            Float(sin(2 * Double.pi * 440 * Double(index) / 16_000) * 0.2)
        }
        service.enqueue(track: .mic, samples: samples, sampleRate: 16_000)

        let segments = try await waitForSegments(2, box: box)
        #expect(segments.contains { $0.isFinal && $0.text == "hello world" })
        #expect(segments.contains { !$0.isFinal && $0.text == "again" })

        let metrics = await box.metrics()
        #expect(metrics.contains { $0.chunksProcessed >= 2 })
        #expect(metrics.contains { $0.realTimeFactor >= 0 })

        await service.stop()
        let counts = await engine.counts()
        #expect(counts.loads == 1)
        #expect(counts.transcribes == 2)
        #expect(counts.unloads == 1)

        collector.cancel()
    }

    @Test func stopWithoutStartIsHarmless() async {
        let engine = MockASREngine(results: [chunkResult(text: "unused")])
        let service = makeService(engine: engine)
        await service.stop()
        let counts = await engine.counts()
        #expect(counts.unloads == 0)
        #expect(service.currentStatus == .disabled)
    }

    private func makeService(engine: MockASREngine) -> LiveCaptionService {
        let config = LiveCaptionConfig(
            windowSeconds: 0.5,
            overlapSeconds: 0.1,
            maxBufferSeconds: 1.0,
            minSpeechRMS: 0,
            sourceSampleRate: 16_000,
            targetSampleRate: 16_000
        )
        let dependencies = LiveCaptionDependencies(
            makeEngine: { engine },
            resample: { samples, _, _ in samples }
        )
        return LiveCaptionService(dependencies: dependencies, config: config)
    }

    private func chunkResult(text: String) -> ASRChunkResult {
        ASRChunkResult(
            text: text,
            tokens: [],
            confidence: 0.9,
            processingTime: 0.01,
            audioDuration: 0.2
        )
    }

    private func waitForSegments(
        _ count: Int,
        box: EventBox,
        timeout: TimeInterval = 3
    ) async throws -> [LiveCaptionSegment] {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let events = await box.snapshot()
            let segments = events.compactMap { event -> LiveCaptionSegment? in
                if case .segment(let segment) = event { return segment }
                return nil
            }
            if segments.count >= count {
                return segments
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        return await box.snapshot().compactMap { event -> LiveCaptionSegment? in
            if case .segment(let segment) = event { return segment }
            return nil
        }
    }
}

private actor MockASREngine: ASREngine {
    nonisolated let descriptor = ASREngineDescriptor(
        engine: "mock",
        modelVersion: "1",
        modelPath: "/tmp/mock",
        sampleRate: 16_000
    )

    private let results: [ASRChunkResult]
    private var index = 0
    private var loads = 0
    private var unloads = 0
    private var transcribes = 0

    init(results: [ASRChunkResult]) {
        self.results = results
    }

    func loadModels(progress: @escaping @Sendable (String) -> Void) async throws {
        loads += 1
        progress("mock ready")
    }

    func transcribe(samples: [Float], source: TrackKind) async throws -> ASRChunkResult {
        transcribes += 1
        let result = results[min(index, results.count - 1)]
        index += 1
        return result
    }

    func unload() async {
        unloads += 1
    }

    func counts() -> (loads: Int, unloads: Int, transcribes: Int) {
        (loads, unloads, transcribes)
    }
}

private actor EventBox {
    private var events: [LiveCaptionEvent] = []

    func append(_ event: LiveCaptionEvent) {
        events.append(event)
    }

    func snapshot() -> [LiveCaptionEvent] {
        events
    }

    func metrics() -> [LiveCaptionMetrics] {
        events.compactMap { event in
            if case .metrics(let metrics) = event { return metrics }
            return nil
        }
    }
}
