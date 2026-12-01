import Foundation
@testable import MeetingCore
import Testing

@Suite("Speaker assignment")
struct SpeakerAssignmentTests {
    @Test func splitsSegmentsAtSpeakerChange() {
        let track = makeTrack(
            offset: 0,
            words: [
                makeWord("hello", 1.0, 1.4),
                makeWord("world", 1.5, 1.9),
            ],
            segmentStart: 1.0,
            segmentEnd: 1.9
        )
        let turns = [
            makeTurn("A", 0.0, 1.45),
            makeTurn("B", 1.45, 2.5),
        ]

        let assigned = SpeakerAssigner.assign(track, turns: turns, fallbackSpeaker: "spk_0")

        #expect(assigned.segments.count == 2)
        #expect(assigned.segments.map(\.speaker) == ["A", "B"])
        #expect(assigned.segments.map(\.text) == ["hello", "world"])
        #expect(assigned.segments[0].id == "system-0")
        #expect(assigned.segments[1].id == "system-1")
        #expect(assigned.segments[0].words[0].id == "system-0-0")
        #expect(assigned.segments[1].words[0].id == "system-1-0")
    }

    @Test func marksOverlappingSpeech() {
        let track = makeTrack(words: [makeWord("both", 1.0, 2.0)])
        let turns = [
            makeTurn("A", 1.0, 1.5),
            makeTurn("B", 1.5, 2.0),
        ]

        let assigned = SpeakerAssigner.assign(track, turns: turns, fallbackSpeaker: "spk_0")
        let segment = assigned.segments[0]
        let overlap = segment.words[0].overlapRatio ?? -1

        #expect(abs(overlap - 0.5) < 0.01)
        #expect(segment.warnings.contains { $0.kind == .speakerOverlap })
        #expect(segment.words[0].speaker == segment.speaker)
    }

    @Test func gapUsesNearestTurnAndLowConfidence() {
        let track = makeTrack(words: [makeWord("far", 5.0, 5.2)])
        let turns = [
            makeTurn("A", 0.0, 1.0),
            makeTurn("B", 2.0, 3.0),
        ]

        let assigned = SpeakerAssigner.assign(track, turns: turns, fallbackSpeaker: "spk_0")
        let segment = assigned.segments[0]

        #expect(segment.speaker == "B")
        #expect((segment.speakerConfidence ?? 1) < 0.5)
        #expect(segment.warnings.contains { $0.kind == .speakerUncertain })
    }

    @Test func appliesTrackOffsetToDiarizationTurns() {
        let track = makeTrack(
            offset: 10,
            words: [makeWord("late", 11.0, 11.4)],
            segmentStart: 10.9,
            segmentEnd: 11.5
        )
        let turns = [makeTurn("A", 0.8, 1.5)]

        let assigned = SpeakerAssigner.assign(track, turns: turns, fallbackSpeaker: "spk_0")

        #expect(assigned.segments[0].speaker == "A")
    }

    @Test func emptyTurnsFallBackWithoutDroppingWords() {
        let track = makeTrack(words: [makeWord("hello", 1.0, 1.2)])

        let assigned = SpeakerAssigner.assign(track, turns: [], fallbackSpeaker: "spk_0")

        #expect(assigned.segments.count == 1)
        #expect(assigned.segments[0].speaker == "spk_0")
        #expect(assigned.segments[0].words[0].speaker == "spk_0")
        #expect(assigned.segments[0].words[0].text == "hello")
    }

    @Test func normalizesTurnsToTrackDuration() {
        let turns = [
            DiarizationTurn(speakerID: "outside", startTime: -5, endTime: -1, confidence: 2),
            DiarizationTurn(speakerID: "A", startTime: -1, endTime: 0.8, confidence: 0.9),
            DiarizationTurn(speakerID: "B", startTime: 1.2, endTime: 99, confidence: 0.9),
            DiarizationTurn(speakerID: "NaN", startTime: .nan, endTime: 2, confidence: 0.9),
        ]

        let normalized = DiarizationTurnNormalizer.normalize(turns, duration: 10)

        #expect(normalized.map(\.speakerID) == ["A", "B"])
        #expect(normalized[0].startTime == 0)
        #expect(normalized[1].endTime == 10)
        #expect(normalized.allSatisfy { $0.startTime >= 0 && $0.endTime <= 10 })
    }

    @Test func fixedLabelsEveryWord() {
        let track = makeTrack(
            words: [
                makeWord("one", 1.0, 1.2),
                makeWord("two", 1.3, 1.5),
            ]
        )

        let labeled = SpeakerAssigner.labelFixed(track, speaker: "me")

        #expect(labeled.segments.count == 1)
        #expect(labeled.segments[0].speaker == "me")
        #expect(labeled.segments[0].words.allSatisfy { $0.speaker == "me" })
        #expect(labeled.segments[0].words.allSatisfy { $0.speakerConfidence == 1 })
        #expect(labeled.segments[0].words.allSatisfy { $0.overlapRatio == 0 })
    }
}

private func makeWord(
    _ text: String,
    _ start: TimeInterval,
    _ end: TimeInterval
) -> TranscriptWord {
    TranscriptWord(
        id: "word-\(text)-\(start)",
        text: text,
        startTime: start,
        endTime: end,
        confidence: 0.9
    )
}

private func makeTurn(
    _ speaker: String,
    _ start: TimeInterval,
    _ end: TimeInterval
) -> DiarizationTurn {
    DiarizationTurn(speakerID: speaker, startTime: start, endTime: end, confidence: 0.9)
}

private func makeTrack(
    offset: TimeInterval = 0,
    words: [TranscriptWord],
    segmentStart: TimeInterval? = nil,
    segmentEnd: TimeInterval? = nil
) -> TrackTranscript {
    let start = segmentStart ?? words.map(\.startTime).min() ?? 0
    let end = segmentEnd ?? words.map(\.endTime).max() ?? 0
    let segment = TranscriptSegment(
        id: "system-0",
        startTime: start,
        endTime: end,
        text: words.map(\.text).joined(separator: " "),
        confidence: 0.9,
        words: words,
        warnings: []
    )
    return TrackTranscript(
        kind: .system,
        startOffsetSeconds: offset,
        durationSeconds: max(10, end + 1),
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
}
