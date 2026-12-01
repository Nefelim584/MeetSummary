import Foundation
import MeetingCore
import Testing

@Suite("Transcript timeline")
struct TranscriptTimelineTests {
    @Test func mergesTracksChronologically() {
        let mic = TrackTranscript(
            kind: .mic,
            startOffsetSeconds: 0,
            durationSeconds: 10,
            language: "en",
            segments: [
                makeSegment(id: "mic-0", text: "mic mid", start: 1.5, end: 2),
            ],
            warnings: [],
            cached: false,
            metadata: metadata
        )
        let system = TrackTranscript(
            kind: .system,
            startOffsetSeconds: 0,
            durationSeconds: 10,
            language: "en",
            segments: [
                makeSegment(id: "system-0", text: "system first", start: 1, end: 1.5),
                makeSegment(id: "system-1", text: "system tie", start: 1.5, end: 2),
                makeSegment(id: "system-2", text: "system last", start: 3, end: 3.5),
            ],
            warnings: [],
            cached: false,
            metadata: metadata
        )
        let transcript = Transcript(
            meetingID: UUID(),
            meetingTitle: "Timeline",
            generatedAt: Date(),
            tracks: [mic, system],
            metrics: metrics
        )

        let ordered = transcript.chronologicalSegments.map {
            "\($0.track.rawValue):\($0.segment.text)"
        }

        #expect(ordered == [
            "system:system first",
            "mic:mic mid",
            "system:system tie",
            "system:system last",
        ])
    }
}

private let metadata = ASRMetadata(
    engine: "parakeet-tdt-0.6b-v3",
    modelVersion: "v3",
    modelPath: "/tmp/models",
    sampleRate: 16_000,
    language: "en",
    languageSource: "NaturalLanguage",
    chunkCount: 1
)

private let metrics = TranscriptMetrics(
    modelLoadSeconds: 0,
    audioDurationSeconds: 10,
    processingSeconds: 0,
    wallTimeSeconds: 0,
    realTimeFactor: 0,
    peakMemoryBytes: nil,
    cacheHits: 0,
    cacheMisses: 0
)

private func makeSegment(
    id: String,
    text: String,
    start: TimeInterval,
    end: TimeInterval
) -> TranscriptSegment {
    TranscriptSegment(
        id: id,
        startTime: start,
        endTime: end,
        text: text,
        confidence: 0.9,
        words: [],
        warnings: []
    )
}
