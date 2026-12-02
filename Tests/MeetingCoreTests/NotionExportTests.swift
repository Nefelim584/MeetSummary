import Foundation
@testable import MeetingCore
import Testing

@Suite("Notion export")
struct NotionExportTests {
    @Test func createsPageAndAppendsInBatches() async throws {
        let transport = MockNotionTransport(
            responses: [pageResponse()] + Array(repeating: (Data(), 200), count: 20)
        )
        let service = NotionExportService(
            config: NotionExportConfig(
                token: "secret-token",
                parentPageID: "parent-page",
                maxBlocksPerRequest: 10,
                requestDelayNanoseconds: 0
            ),
            transport: transport
        )

        let meeting = makeMeeting()
        let result = try await service.export(
            meeting: meeting,
            summary: makeSummary(meeting: meeting),
            transcript: makeTranscript(meeting: meeting, segmentCount: 120),
            speakers: nil
        )

        let requests = transport.recordedRequests()
        #expect(requests.count > 1)
        #expect(requests.first?.request.httpMethod == "POST")
        #expect(requests.first?.request.url?.path == "/v1/pages")
        #expect(requests.first?.request.value(forHTTPHeaderField: "Authorization")
            == "Bearer secret-token")
        #expect(requests.first?.request.value(forHTTPHeaderField: "Notion-Version")
            == "2022-06-28")
        #expect(result.pageID == "page-123")
        #expect(result.appendedBatches == requests.count - 1)
        #expect(result.blockCount > 120)

        for recorded in requests {
            let body = try #require(recorded.request.httpBody)
            let json = try #require(
                try JSONSerialization.jsonObject(with: body) as? [String: Any]
            )
            let children = try #require(json["children"] as? [[String: Any]])
            #expect(children.count <= 10)
        }

        let firstBody = try #require(requests.first?.request.httpBody)
        let firstJSON = try #require(
            try JSONSerialization.jsonObject(with: firstBody) as? [String: Any]
        )
        let children = try #require(firstJSON["children"] as? [[String: Any]])
        let headings = children.compactMap { block -> String? in
            guard block["type"] as? String == "heading_2" else { return nil }
            return block["heading_2"].flatMap { value -> String? in
                guard let payload = value as? [String: Any],
                      let rich = payload["rich_text"] as? [[String: Any]],
                      let text = rich.first?["text"] as? [String: Any]
                else { return nil }
                return text["content"] as? String
            }
        }
        #expect(headings.contains("Summary"))
        #expect(headings.contains("Action items"))
    }

    @Test func requiresTokenAndParentPage() async {
        let service = NotionExportService(
            config: NotionExportConfig(token: "", parentPageID: ""),
            transport: MockNotionTransport(responses: [])
        )
        let meeting = makeMeeting()
        do {
            _ = try await service.export(
                meeting: meeting,
                summary: nil,
                transcript: nil,
                speakers: nil
            )
            Issue.record("expected notConfigured")
        } catch let error as NotionExportError {
            if case .notConfigured = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test func surfacesHTTPError() async {
        let transport = MockNotionTransport(responses: [
            (Data(#"{"message":"invalid token"}"#.utf8), 401)
        ])
        let service = NotionExportService(
            config: NotionExportConfig(
                token: "bad",
                parentPageID: "parent",
                requestDelayNanoseconds: 0
            ),
            transport: transport
        )
        do {
            _ = try await service.export(
                meeting: makeMeeting(),
                summary: nil,
                transcript: nil,
                speakers: nil
            )
            Issue.record("expected HTTP error")
        } catch let error as NotionExportError {
            #expect(error.errorDescription?.contains("401") == true)
            #expect(error.errorDescription?.contains("invalid token") == true)
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    private func pageResponse() -> (Data, Int) {
        let json = #"{"id":"page-123","url":"https://www.notion.so/page-123"}"#
        return (Data(json.utf8), 200)
    }

    private func makeMeeting() -> MeetingMetadata {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryNotionTests-\(UUID().uuidString)", isDirectory: true)
        return MeetingMetadata(
            id: UUID(),
            title: "Notion export test",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
            macOSVersion: "26.7.3",
            status: .finished,
            durationSeconds: 600,
            directory: directory.path,
            tracks: []
        )
    }

    private func makeSummary(meeting: MeetingMetadata) -> MeetingSummary {
        MeetingSummary(
            meetingID: meeting.id,
            meetingTitle: meeting.title,
            generatedAt: Date(timeIntervalSince1970: 1_700_000_100),
            model: "test",
            promptVersion: "test",
            summary: "A short summary.",
            decisions: ["Ship the connector."],
            actionItems: [
                SummaryActionItem(
                    text: "Add the token in Settings.",
                    owner: "Me",
                    timestamp: "00:01:00"
                )
            ],
            openQuestions: ["Does the parent page exist?"],
            chunkCount: 1
        )
    }

    private func makeTranscript(
        meeting: MeetingMetadata,
        segmentCount: Int
    ) -> Transcript {
        let segments = (0..<segmentCount).map { index in
            TranscriptSegment(
                id: "seg-\(index)",
                startTime: Double(index),
                endTime: Double(index) + 0.9,
                text: "Segment \(index)",
                confidence: 0.9,
                words: [],
                warnings: []
            )
        }
        let track = TrackTranscript(
            kind: .system,
            startOffsetSeconds: 0,
            durationSeconds: Double(segmentCount),
            language: "en",
            segments: segments,
            warnings: [],
            cached: false,
            metadata: ASRMetadata(
                engine: "test",
                modelVersion: "1",
                modelPath: "/tmp",
                sampleRate: 16_000,
                language: "en",
                languageSource: "test",
                chunkCount: 1
            )
        )
        return Transcript(
            meetingID: meeting.id,
            meetingTitle: meeting.title,
            generatedAt: Date(timeIntervalSince1970: 1_700_000_100),
            tracks: [track],
            metrics: TranscriptMetrics(
                modelLoadSeconds: 0,
                audioDurationSeconds: Double(segmentCount),
                processingSeconds: 0,
                wallTimeSeconds: 0,
                realTimeFactor: 0,
                peakMemoryBytes: nil,
                cacheHits: 0,
                cacheMisses: 0
            )
        )
    }
}

private final class MockNotionTransport: NotionTransport, @unchecked Sendable {
    struct Recorded {
        let request: URLRequest
    }

    private let lock = NSLock()
    private var requests: [Recorded] = []
    private var responses: [(Data, Int)]

    init(responses: [(Data, Int)]) {
        self.responses = responses
    }

    func send(_ request: URLRequest) async throws -> (data: Data, statusCode: Int) {
        let response = lock.withLock { () -> (Data, Int)? in
            requests.append(Recorded(request: request))
            guard !responses.isEmpty else { return nil }
            return responses.removeFirst()
        }
        guard let response else {
            throw NotionExportError.invalidResponse
        }
        return response
    }

    func recordedRequests() -> [Recorded] {
        lock.withLock { requests }
    }
}
