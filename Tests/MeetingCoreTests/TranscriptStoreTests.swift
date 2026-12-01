import Foundation
import MeetingCore
import Testing

@Suite("Transcript store")
struct TranscriptStoreTests {
    @Test func roundTripsAndValidates() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let transcript = makeTranscript()

        try TranscriptStore.write(transcript, to: root)
        let loaded = try TranscriptStore.load(from: root)
        #expect(loaded == transcript)
        #expect(loaded.track(.mic)?.segments.first?.words.first?.text == "hello")
    }

    @Test func rejectsUnsupportedSchema() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var transcript = makeTranscript()
        transcript.schemaVersion = 99

        do {
            try TranscriptStore.write(transcript, to: root)
            Issue.record("expected invalid schema error")
        } catch let error as TranscriptStoreError {
            if case .invalid = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        }
    }

    @Test func rejectsWordsOutsideSegment() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var transcript = makeTranscript()
        transcript.tracks[0].segments[0].words[0].startTime = -1

        do {
            try TranscriptStore.write(transcript, to: root)
            Issue.record("expected invalid timing error")
        } catch let error as TranscriptStoreError {
            if case .invalid = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        }
    }

    @Test func rejectsDuplicateTracks() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var transcript = makeTranscript()
        transcript.tracks.append(transcript.tracks[0])

        do {
            try TranscriptStore.write(transcript, to: root)
            Issue.record("expected duplicate track error")
        } catch let error as TranscriptStoreError {
            if case .invalid = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        }
    }

    private func makeTranscript() -> Transcript {
        let word = TranscriptWord(
            id: "mic-0-0",
            text: "hello",
            startTime: 1,
            endTime: 1.5,
            confidence: 0.9,
            speaker: "me",
            speakerConfidence: 1,
            overlapRatio: 0
        )
        let segment = TranscriptSegment(
            id: "mic-0",
            startTime: 1,
            endTime: 1.5,
            text: "hello",
            confidence: 0.9,
            words: [word],
            warnings: [],
            speaker: "me",
            speakerConfidence: 1,
            overlapRatio: 0
        )
        let track = TrackTranscript(
            kind: .mic,
            startOffsetSeconds: 0,
            durationSeconds: 10,
            language: "en",
            segments: [segment],
            warnings: [],
            cached: false,
            metadata: ASRMetadata(
                engine: "parakeet-tdt-0.6b-v3",
                modelVersion: "v3",
                modelPath: "/tmp/models",
                sampleRate: 16_000,
                language: "en",
                languageSource: "NaturalLanguage",
                chunkCount: 1
            )
        )
        return Transcript(
            meetingID: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            meetingTitle: "Test",
            generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            tracks: [track],
            metrics: TranscriptMetrics(
                modelLoadSeconds: 1,
                audioDurationSeconds: 10,
                processingSeconds: 0.5,
                wallTimeSeconds: 1.5,
                realTimeFactor: 0.05,
                peakMemoryBytes: 1_000,
                cacheHits: 0,
                cacheMisses: 1
            ),
            speakerStats: [
                SpeakerStats(
                    speakerID: "me",
                    talkTimeSeconds: 0.5,
                    turns: 1,
                    wordCount: 1
                ),
            ]
        )
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryTranscriptTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
