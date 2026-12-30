import Foundation
@testable import MeetingCore
import Testing

@Suite("Diarization service")
struct DiarizationServiceTests {
    @Test func labelsSystemSpeakersAndWritesRegistry() async throws {
        let fake = FakeDiarizationEngine(turns: fixtureTurns)
        let fixture = try makeFixture(fake: fake)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let service = DiarizationService(dependencies: fixture.dependencies)

        let outcome = try await service.diarize(
            meeting: fixture.meeting,
            transcript: fixture.transcript,
            options: DiarizationOptions()
        )

        let diarizeCalls = await fake.diarizeCalls
        let loadCalls = await fake.loadCalls
        #expect(diarizeCalls == 1)
        #expect(loadCalls == 1)
        #expect(outcome.transcript.schemaVersion == Transcript.currentSchemaVersion)
        #expect(outcome.transcript.track(.mic)?.segments.allSatisfy { $0.speaker == "me" } == true)
        #expect(outcome.transcript.track(.system)?.segments.compactMap(\.speaker) == ["spk_0", "spk_1"])
        #expect(outcome.registry.speakers.map(\.id) == ["me", "spk_0", "spk_1"])
        #expect(outcome.registry.speaker("me")?.firstSeen == 0.4)
        #expect(outcome.registry.speaker("spk_0")?.firstSeen == 1.2)
        #expect(outcome.registry.speaker("spk_1")?.firstSeen == 2.2)
        #expect(outcome.stats.first { $0.speakerID == "me" }?.wordCount == 2)
        #expect(outcome.stats.first { $0.speakerID == "spk_0" }?.wordCount == 1)
        #expect(outcome.stats.first { $0.speakerID == "spk_1" }?.wordCount == 1)

        let writtenTranscript = try TranscriptStore.load(from: fixture.root)
        let writtenRegistry = try SpeakerStore.load(from: fixture.root)
        // ISO-8601 on disk has second precision; every other field must round-trip.
        var expected = outcome.transcript
        expected.generatedAt = writtenTranscript.generatedAt
        #expect(writtenTranscript == expected)
        #expect(writtenRegistry == outcome.registry)
    }

    @Test func oneToOneSkipsDiarizer() async throws {
        let fake = FakeDiarizationEngine(turns: fixtureTurns)
        let fixture = try makeFixture(fake: fake)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let service = DiarizationService(dependencies: fixture.dependencies)

        let outcome = try await service.diarize(
            meeting: fixture.meeting,
            transcript: fixture.transcript,
            options: DiarizationOptions(oneToOne: true)
        )

        let diarizeCalls = await fake.diarizeCalls
        let loadCalls = await fake.loadCalls
        #expect(diarizeCalls == 0)
        #expect(loadCalls == 0)
        #expect(outcome.modelLoadSeconds == 0)
        #expect(outcome.transcript.track(.mic)?.segments.allSatisfy { $0.speaker == "me" } == true)
        #expect(outcome.transcript.track(.system)?.segments.allSatisfy { $0.speaker == "them" } == true)
        #expect(outcome.registry.speakers.map(\.id) == ["me", "them"])
    }

    @Test func diarizeMicLabelsBothTracks() async throws {
        let fake = FakeDiarizationEngine(turns: fixtureTurns)
        let fixture = try makeFixture(fake: fake)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let service = DiarizationService(dependencies: fixture.dependencies)

        let outcome = try await service.diarize(
            meeting: fixture.meeting,
            transcript: fixture.transcript,
            options: DiarizationOptions(diarizeMic: true)
        )

        let diarizeCalls = await fake.diarizeCalls
        let loadCalls = await fake.loadCalls
        #expect(loadCalls == 1)
        #expect(diarizeCalls == 2)
        let micSpeakers = outcome.transcript.track(.mic)?.segments.compactMap(\.speaker) ?? []
        let systemSpeakers = outcome.transcript.track(.system)?.segments.compactMap(\.speaker) ?? []
        #expect(micSpeakers.prefix(2).allSatisfy { $0.hasPrefix("mic_spk_") })
        #expect(systemSpeakers == ["spk_0", "spk_1"])
        let ids = Set(outcome.registry.speakers.map(\.id))
        #expect(ids.contains("mic_spk_0"))
        #expect(ids.contains("mic_spk_1"))
        #expect(ids.contains("spk_0"))
        #expect(ids.contains("spk_1"))
    }

    @Test func dropsTurnsOutsideTheTrack() async throws {
        let fake = FakeDiarizationEngine(turns: [
            DiarizationTurn(speakerID: "outside", startTime: -5, endTime: -1, confidence: 0.9),
            DiarizationTurn(speakerID: "A", startTime: -1, endTime: 0.8, confidence: 0.9),
            DiarizationTurn(speakerID: "B", startTime: 1.2, endTime: 99, confidence: 0.9),
        ])
        let fixture = try makeFixture(fake: fake)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let service = DiarizationService(dependencies: fixture.dependencies)

        let outcome = try await service.diarize(
            meeting: fixture.meeting,
            transcript: fixture.transcript,
            options: DiarizationOptions()
        )

        #expect(outcome.registry.speakers.map(\.id) == ["me", "spk_0", "spk_1"])
        #expect(outcome.registry.speaker("spk_0")?.firstSeen == 1.0)
        #expect(outcome.registry.speaker("spk_1")?.firstSeen == 2.2)
    }

    @Test func rejectsConflictingOptions() async throws {
        let fake = FakeDiarizationEngine(turns: [])
        let fixture = try makeFixture(fake: fake)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let service = DiarizationService(dependencies: fixture.dependencies)

        do {
            _ = try await service.diarize(
                meeting: fixture.meeting,
                transcript: fixture.transcript,
                options: DiarizationOptions(diarizeMic: true, oneToOne: true)
            )
            Issue.record("expected conflicting options error")
        } catch let error as DiarizationServiceError {
            if case .conflictingOptions = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        }
    }

    @Test func addsEchoWarning() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let meeting = makeMeeting(root: root)
        let words = (0..<5).map { index in
            TranscriptWord(
                id: "word-\(index)",
                text: "same\(index)",
                startTime: Double(index) + 1,
                endTime: Double(index) + 1.3,
                confidence: 0.9
            )
        }
        let mic = makeEchoTrack(kind: .mic, words: words, offset: 0, duration: 10)
        let system = makeEchoTrack(kind: .system, words: words, offset: 0, duration: 10)
        let transcript = Transcript(
            meetingID: meeting.id,
            meetingTitle: meeting.title,
            generatedAt: Date(),
            tracks: [mic, system],
            metrics: emptyMetrics
        )
        let fake = FakeDiarizationEngine(turns: [])
        let service = DiarizationService(
            dependencies: DiarizationDependencies(
                makeEngine: { fake },
                convertAudio: { _ in [Float](repeating: 0, count: 1_600) },
                modelDirectory: root
            )
        )

        let outcome = try await service.diarize(
            meeting: meeting,
            transcript: transcript,
            options: DiarizationOptions(oneToOne: true)
        )

        let diarizeCalls = await fake.diarizeCalls
        #expect(diarizeCalls == 0)
        #expect(outcome.transcript.warnings.contains { $0.kind == .echoSuspected })
    }

    @Test func unloadsEngineWhenDiarizationFails() async throws {
        let fake = FakeDiarizationEngine(
            turns: fixtureTurns,
            diarizeError: DiarizationEngineError.processingFailed("simulated failure")
        )
        let fixture = try makeFixture(fake: fake)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let service = DiarizationService(dependencies: fixture.dependencies)

        do {
            _ = try await service.diarize(
                meeting: fixture.meeting,
                transcript: fixture.transcript,
                options: DiarizationOptions()
            )
            Issue.record("expected processingFailed")
        } catch is DiarizationEngineError {
            // expected
        }

        #expect(await fake.unloadCalls == 1)
        #expect(await service.hasLoadedEngine == false)
    }

    @Test func unloadsEngineWhenCancelledMidDiarization() async throws {
        let fake = FakeDiarizationEngine(
            turns: fixtureTurns,
            diarizeError: CancellationError()
        )
        let fixture = try makeFixture(fake: fake)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let service = DiarizationService(dependencies: fixture.dependencies)

        do {
            _ = try await service.diarize(
                meeting: fixture.meeting,
                transcript: fixture.transcript,
                options: DiarizationOptions()
            )
            Issue.record("expected CancellationError")
        } catch is CancellationError {
            // expected
        }

        #expect(await fake.unloadCalls == 1)
        #expect(await service.hasLoadedEngine == false)
    }

    @Test func recomputesTopLevelWarningsOnReDiarizationAndReusesPreloadedAudio() async throws {
        let convertCounter = ConvertCounter()
        let emptyFake = FakeDiarizationEngine(turns: [])
        var fixture = try makeFixture(fake: emptyFake)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.dependencies.convertAudio = { _ in
            convertCounter.increment()
            return [Float](repeating: 0, count: 1_600)
        }

        // Inject a stale top-level echo warning even though mic and system words differ.
        fixture.transcript.warnings = [
            TranscriptWarning(kind: .echoSuspected, message: "stale echo"),
        ]

        let emptyService = DiarizationService(dependencies: fixture.dependencies)
        let first = try await emptyService.diarize(
            meeting: fixture.meeting,
            transcript: fixture.transcript,
            options: DiarizationOptions(),
            preloadedAudio: [.system: [Float](repeating: 0.1, count: 1_600)]
        )

        // Preloaded audio avoided re-decoding system.wav; stale echo warning was dropped;
        // fresh track-level `.speakerUncertain` warning surfaced in top-level `warnings`.
        #expect(convertCounter.value == 0)
        #expect(!first.transcript.warnings.contains { $0.kind == .echoSuspected })
        #expect(first.transcript.warnings.contains { $0.kind == .speakerUncertain })

        // Re-diarize with valid turns -> stale `.speakerUncertain` warning disappears cleanly.
        let cleanFake = FakeDiarizationEngine(turns: fixtureTurns)
        fixture.dependencies.makeEngine = { cleanFake }
        let cleanService = DiarizationService(dependencies: fixture.dependencies)
        let second = try await cleanService.diarize(
            meeting: fixture.meeting,
            transcript: first.transcript,
            options: DiarizationOptions(),
            preloadedAudio: [.system: [Float](repeating: 0.1, count: 1_600)]
        )
        #expect(convertCounter.value == 0)
        #expect(!second.transcript.warnings.contains { $0.kind == .speakerUncertain })
    }
}

private final class ConvertCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

private actor FakeDiarizationEngine: DiarizationEngine {
    nonisolated let descriptor = DiarizationEngineDescriptor(
        engine: "fake",
        modelVersion: "1",
        modelPath: "/tmp/fake",
        sampleRate: 16_000
    )
    private let turns: [DiarizationTurn]
    private let diarizeError: Error?
    private var _loadCalls = 0
    private var _diarizeCalls = 0
    private var _unloadCalls = 0

    init(turns: [DiarizationTurn], diarizeError: Error? = nil) {
        self.turns = turns
        self.diarizeError = diarizeError
    }

    var loadCalls: Int { _loadCalls }
    var diarizeCalls: Int { _diarizeCalls }
    var unloadCalls: Int { _unloadCalls }

    func loadModels(progress: @escaping @Sendable (String) -> Void) async throws {
        _loadCalls += 1
        progress("fake model loaded")
    }

    func diarize(samples: [Float]) async throws -> DiarizationOutput {
        _diarizeCalls += 1
        if let diarizeError {
            throw diarizeError
        }
        return DiarizationOutput(
            turns: turns,
            speakerCount: Set(turns.map(\.speakerID)).count,
            processingTime: 0.25
        )
    }

    func unload() async {
        _unloadCalls += 1
    }
}

private struct Fixture {
    var root: URL
    var meeting: MeetingMetadata
    var transcript: Transcript
    var dependencies: DiarizationDependencies
}

private func makeFixture(fake: FakeDiarizationEngine) throws -> Fixture {
    let root = try temporaryDirectory()
    let meeting = makeMeeting(root: root)
    let transcript = makeTranscript(meeting: meeting)
    try Data("fake mic".utf8).write(to: root.appendingPathComponent("mic.wav"))
    try Data("fake system".utf8).write(to: root.appendingPathComponent("system.wav"))
    return Fixture(
        root: root,
        meeting: meeting,
        transcript: transcript,
        dependencies: DiarizationDependencies(
            makeEngine: { fake },
            convertAudio: { _ in [Float](repeating: 0, count: 1_600) },
            modelDirectory: root
        )
    )
}

private func makeMeeting(root: URL) -> MeetingMetadata {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    return MeetingMetadata(
        id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
        title: "Diarization test",
        createdAt: now,
        updatedAt: now,
        macOSVersion: "26.0",
        status: .finished,
        durationSeconds: 10,
        directory: root.path,
        tracks: [
            AudioTrackMetadata(
                kind: .mic,
                fileName: "mic.wav",
                sampleRate: 16_000,
                channelCount: 1,
                durationSeconds: 10,
                firstHostTime: nil,
                startOffsetSeconds: 0
            ),
            AudioTrackMetadata(
                kind: .system,
                fileName: "system.wav",
                sampleRate: 16_000,
                channelCount: 1,
                durationSeconds: 10,
                firstHostTime: nil,
                startOffsetSeconds: 1
            ),
        ]
    )
}

private func makeTranscript(meeting: MeetingMetadata) -> Transcript {
    let micWords = [
        TranscriptWord(id: "m0", text: "hello", startTime: 0.4, endTime: 0.6, confidence: 0.9),
        TranscriptWord(id: "m1", text: "there", startTime: 1.4, endTime: 1.6, confidence: 0.9),
    ]
    let systemWords = [
        TranscriptWord(id: "s0", text: "alpha", startTime: 1.5, endTime: 1.7, confidence: 0.9),
        TranscriptWord(id: "s1", text: "beta", startTime: 2.5, endTime: 2.7, confidence: 0.9),
    ]
    let mic = TrackTranscript(
        kind: .mic,
        startOffsetSeconds: 0,
        durationSeconds: 10,
        language: "en",
        segments: [
            TranscriptSegment(
                id: "mic-0",
                startTime: 0.3,
                endTime: 1.7,
                text: "hello there",
                confidence: 0.9,
                words: micWords,
                warnings: []
            ),
        ],
        warnings: [],
        cached: false,
        metadata: asrMetadata
    )
    let system = TrackTranscript(
        kind: .system,
        startOffsetSeconds: 1,
        durationSeconds: 10,
        language: "en",
        segments: [
            TranscriptSegment(
                id: "system-0",
                startTime: 1.4,
                endTime: 2.8,
                text: "alpha beta",
                confidence: 0.9,
                words: systemWords,
                warnings: []
            ),
        ],
        warnings: [],
        cached: false,
        metadata: asrMetadata
    )
    return Transcript(
        meetingID: meeting.id,
        meetingTitle: meeting.title,
        generatedAt: Date(),
        tracks: [mic, system],
        metrics: emptyMetrics
    )
}

private func makeEchoTrack(
    kind: TrackKind,
    words: [TranscriptWord],
    offset: TimeInterval,
    duration: TimeInterval
) -> TrackTranscript {
    TrackTranscript(
        kind: kind,
        startOffsetSeconds: offset,
        durationSeconds: duration,
        language: "en",
        segments: [
            TranscriptSegment(
                id: "\(kind.rawValue)-0",
                startTime: words.first?.startTime ?? 0,
                endTime: words.last?.endTime ?? 0,
                text: words.map(\.text).joined(separator: " "),
                confidence: 0.9,
                words: words,
                warnings: []
            ),
        ],
        warnings: [],
        cached: false,
        metadata: asrMetadata
    )
}

private let fixtureTurns = [
    DiarizationTurn(speakerID: "A", startTime: 0.2, endTime: 0.8, confidence: 0.9),
    DiarizationTurn(speakerID: "B", startTime: 1.2, endTime: 1.8, confidence: 0.9),
]

private let asrMetadata = ASRMetadata(
    engine: "parakeet-tdt-0.6b-v3",
    modelVersion: "v3",
    modelPath: "/tmp/models",
    sampleRate: 16_000,
    language: "en",
    languageSource: "NaturalLanguage",
    chunkCount: 1
)

private let emptyMetrics = TranscriptMetrics(
    modelLoadSeconds: 0,
    audioDurationSeconds: 10,
    processingSeconds: 0,
    wallTimeSeconds: 0,
    realTimeFactor: 0,
    peakMemoryBytes: nil,
    cacheHits: 0,
    cacheMisses: 0
)

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("MeetSummaryDiarizationTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
