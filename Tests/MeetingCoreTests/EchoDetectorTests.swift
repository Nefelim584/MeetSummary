import Foundation
@testable import MeetingCore
import Testing

@Suite("Echo detection")
struct EchoDetectorTests {
    @Test func detectsRepeatedWordsNearTheSameTimes() {
        let words = (0..<5).map { index in
            TranscriptWord(
                id: "w\(index)",
                text: "token\(index)",
                startTime: Double(index),
                endTime: Double(index) + 0.4,
                confidence: 0.9
            )
        }
        let mic = makeTrack(kind: .mic, words: words)
        let system = makeTrack(kind: .system, words: words)

        #expect(EchoDetector.suspectsEcho(mic: mic, system: system))
    }

    @Test func ignoresDifferentSpeech() {
        let micWords = (0..<5).map { index in
            TranscriptWord(
                id: "m\(index)",
                text: "mic\(index)",
                startTime: Double(index),
                endTime: Double(index) + 0.4,
                confidence: 0.9
            )
        }
        let systemWords = (0..<5).map { index in
            TranscriptWord(
                id: "s\(index)",
                text: "system\(index)",
                startTime: Double(index),
                endTime: Double(index) + 0.4,
                confidence: 0.9
            )
        }
        let mic = makeTrack(kind: .mic, words: micWords)
        let system = makeTrack(kind: .system, words: systemWords)

        #expect(!EchoDetector.suspectsEcho(mic: mic, system: system))
    }

    @Test func requiresEnoughWords() {
        let words = [
            TranscriptWord(id: "a", text: "same", startTime: 1, endTime: 1.2, confidence: 0.9),
            TranscriptWord(id: "b", text: "same", startTime: 2, endTime: 2.2, confidence: 0.9),
        ]
        let mic = makeTrack(kind: .mic, words: words)
        let system = makeTrack(kind: .system, words: words)

        #expect(!EchoDetector.suspectsEcho(mic: mic, system: system))
    }
}

private func makeTrack(kind: TrackKind, words: [TranscriptWord]) -> TrackTranscript {
    let segment = TranscriptSegment(
        id: "\(kind.rawValue)-0",
        startTime: words.map(\.startTime).min() ?? 0,
        endTime: words.map(\.endTime).max() ?? 0,
        text: words.map(\.text).joined(separator: " "),
        confidence: 0.9,
        words: words,
        warnings: []
    )
    return TrackTranscript(
        kind: kind,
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
}
