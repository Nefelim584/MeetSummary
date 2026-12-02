import Foundation
@testable import MeetingCore

struct SummaryFixture {
    let meeting: MeetingMetadata
    let transcript: Transcript
    let registry: SpeakerRegistry

    init(turnTexts: [String]) {
        let id = UUID(uuidString: "55555555-5555-5555-5555-555555555555")!
        let date = Date(timeIntervalSince1970: 1_796_119_200)
        meeting = MeetingMetadata(
            id: id,
            title: "Summary test",
            createdAt: date,
            updatedAt: date,
            macOSVersion: "26.0",
            status: .finished,
            durationSeconds: Double(turnTexts.count) * 30,
            directory: "/tmp/summary-test",
            tracks: [
                AudioTrackMetadata(
                    kind: .system,
                    fileName: "system.wav",
                    sampleRate: 16_000,
                    channelCount: 1,
                    durationSeconds: Double(turnTexts.count) * 30,
                    firstHostTime: nil,
                    startOffsetSeconds: 0
                ),
            ]
        )
        let segments = turnTexts.enumerated().map { index, text in
            TranscriptSegment(
                id: "system-\(index)",
                startTime: Double(index) * 30,
                endTime: Double(index) * 30 + 28,
                text: text,
                confidence: 0.95,
                words: [],
                warnings: [],
                speaker: "spk_0",
                speakerConfidence: 1,
                overlapRatio: 0
            )
        }
        transcript = Transcript(
            meetingID: id,
            meetingTitle: meeting.title,
            generatedAt: date,
            tracks: [
                TrackTranscript(
                    kind: .system,
                    startOffsetSeconds: 0,
                    durationSeconds: meeting.durationSeconds,
                    language: "en",
                    segments: segments,
                    warnings: [],
                    cached: false,
                    metadata: ASRMetadata(
                        engine: "parakeet-tdt-0.6b-v3",
                        modelVersion: "v3",
                        modelPath: "/tmp/models",
                        sampleRate: 16_000,
                        language: "en",
                        languageSource: "test",
                        chunkCount: 1
                    )
                ),
            ],
            metrics: TranscriptMetrics(
                modelLoadSeconds: 0,
                audioDurationSeconds: meeting.durationSeconds,
                processingSeconds: 0,
                wallTimeSeconds: 0,
                realTimeFactor: 0,
                peakMemoryBytes: nil,
                cacheHits: 0,
                cacheMisses: 0
            )
        )
        registry = SpeakerRegistry(
            meetingID: id,
            speakers: [
                SpeakerInfo(
                    id: "spk_0",
                    displayName: "Alice",
                    color: SpeakerStore.color(forIndex: 0),
                    track: .system,
                    firstSeen: 0
                ),
            ]
        )
    }
}

func summaryLLMConfig() -> LLMConfig {
    LLMConfig(
        executable: URL(fileURLWithPath: "/bin/echo"),
        modelPath: URL(fileURLWithPath: "/tmp/summary-test-model.gguf")
    )
}

func summaryChatEnvelope(_ content: String) -> String {
    let object: [String: Any] = [
        "choices": [["message": ["content": content]]],
        "usage": ["completion_tokens": 7],
    ]
    let data = try! JSONSerialization.data(withJSONObject: object)
    return String(decoding: data, as: UTF8.self)
}

func validSummaryJSON(timestamp: String = "00:00:00") -> String {
    """
    {
      "summary": "Alice reviewed the plan and agreed to proceed.",
      "decisions": ["Proceed with the two-stage rollout."],
      "action_items": [
        {"text": "Alice will prepare the rollout checklist.", "owner": "Alice", "due": null, "timestamp": "\(timestamp)"}
      ],
      "open_questions": ["When will the pilot feedback arrive?"]
    }
    """
}

actor SummaryLLMStub {
    private var responses: [String]
    private let failure: Error?
    private var storedRequests: [URLRequest] = []

    init(responses: [String]) {
        self.responses = responses
        self.failure = nil
    }

    init(failure: Error) {
        self.responses = []
        self.failure = failure
    }

    func respond(_ request: URLRequest) async throws -> LLMHTTPResponse {
        storedRequests.append(request)
        if let failure {
            throw failure
        }
        let content: String
        if responses.count > 1 {
            content = responses.removeFirst()
        } else {
            content = responses.first ?? ""
        }
        return LLMHTTPResponse(
            data: Data(summaryChatEnvelope(content).utf8),
            statusCode: 200
        )
    }

    var requests: [URLRequest] {
        storedRequests
    }
}

func summaryClient(stub: SummaryLLMStub) -> LLMClient {
    LLMClient(config: summaryLLMConfig()) { request in
        try await stub.respond(request)
    }
}
