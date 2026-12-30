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

    @Test func splitWithoutWhitespaceDropsZeroCharacters() {
        let pieceA = String(repeating: "a", count: NotionBlockBuilder.richTextLimit)
        let boundary = "X"
        let pieceB = String(repeating: "b", count: NotionBlockBuilder.richTextLimit - 1)
        let boundary2 = "Y"
        let tail = "tail123"
        let input = pieceA + boundary + pieceB + boundary2 + tail

        let chunks = NotionBlockBuilder.split(input)
        #expect(chunks.count == 3)
        #expect(chunks.allSatisfy { $0.count <= NotionBlockBuilder.richTextLimit })
        #expect(chunks.joined() == input)
        #expect(chunks[1].first == "X")
        #expect(chunks[2].first == "Y")
    }

    @Test func splitsLongActionItemsAndTruncatesLongTitle() async throws {
        let transport = MockNotionTransport(
            responses: [pageResponse(), (Data(), 200), (Data(), 200)]
        )
        let service = NotionExportService(
            config: NotionExportConfig(
                token: "secret",
                parentPageID: "parent",
                maxBlocksPerRequest: 100,
                requestDelayNanoseconds: 0
            ),
            transport: transport
        )

        var meeting = makeMeeting()
        meeting.title = String(repeating: "T", count: 2_500)
        let longAction = String(repeating: "word ", count: 600) // 3000 chars
        let summary = MeetingSummary(
            meetingID: meeting.id,
            meetingTitle: meeting.title,
            generatedAt: Date(timeIntervalSince1970: 1_700_000_100),
            model: "test",
            promptVersion: "v1",
            summary: "Short summary.",
            decisions: [],
            actionItems: [SummaryActionItem(text: longAction, owner: "Alice")],
            openQuestions: [],
            chunkCount: 1
        )

        _ = try await service.export(
            meeting: meeting,
            summary: summary,
            transcript: nil,
            speakers: nil
        )

        let body = try #require(transport.recordedRequests().first?.request.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let props = try #require(json["properties"] as? [String: Any])
        let titleProp = try #require(props["title"] as? [String: Any])
        let titleItems = try #require(titleProp["title"] as? [[String: Any]])
        let titleContent = try #require((titleItems.first?["text"] as? [String: Any])?["content"] as? String)
        #expect(titleContent.count == NotionBlockBuilder.titleLimit)

        let children = try #require(json["children"] as? [[String: Any]])
        let todoContents: [String] = children.compactMap { block in
            guard block["type"] as? String == "to_do",
                  let payload = block["to_do"] as? [String: Any],
                  let rich = payload["rich_text"] as? [[String: Any]],
                  let text = rich.first?["text"] as? [String: Any]
            else { return nil }
            return text["content"] as? String
        }
        #expect(todoContents.count >= 2)
        #expect(todoContents.allSatisfy { $0.count <= NotionBlockBuilder.richTextLimit })
    }

    @Test func placesDelayBetweenRequestsAndNotAfterLast() async throws {
        // 1 batch only -> 0 sleeps even with large delay configured!
        let singleTransport = MockNotionTransport(responses: [pageResponse()])
        let singleService = NotionExportService(
            config: NotionExportConfig(
                token: "secret",
                parentPageID: "parent",
                maxBlocksPerRequest: 100,
                requestDelayNanoseconds: 2_000_000_000 // 2s if mistakenly slept!
            ),
            transport: singleTransport
        )
        let singleStart = Date()
        _ = try await singleService.export(
            meeting: makeMeeting(),
            summary: nil,
            transcript: nil,
            speakers: nil
        )
        #expect(Date().timeIntervalSince(singleStart) < 0.5)

        // 2 batches (createPage + 1 append) -> exactly 1 delay BEFORE append, 0 AFTER append.
        let multiTransport = MockNotionTransport(
            responses: [pageResponse(), (Data(), 200)]
        )
        let multiService = NotionExportService(
            config: NotionExportConfig(
                token: "secret",
                parentPageID: "parent",
                maxBlocksPerRequest: 5,
                requestDelayNanoseconds: 120_000_000 // 120 ms
            ),
            transport: multiTransport
        )
        let meeting = makeMeeting()
        let multiStart = Date()
        _ = try await multiService.export(
            meeting: meeting,
            summary: nil,
            transcript: makeTranscript(meeting: meeting, segmentCount: 6),
            speakers: nil
        )
        let elapsed = Date().timeIntervalSince(multiStart)
        let recorded = multiTransport.recordedRequests()
        #expect(recorded.count == 2)
        let gapBetweenCreateAndAppend = recorded[1].timestamp.timeIntervalSince(recorded[0].timestamp)
        #expect(gapBetweenCreateAndAppend >= 0.10)
        // Must not sleep a second time after the final append.
        #expect(elapsed < 0.22)
    }

    @Test func retriesOnHTTP429WithRetryAfter() async throws {
        let transport = MockNotionTransport(headerResponses: [
            NotionHTTPResponse(data: Data(#"{"message":"rate limited"}"#.utf8), statusCode: 429, retryAfterSeconds: 0.02),
            NotionHTTPResponse(data: pageResponse().0, statusCode: 200, retryAfterSeconds: nil),
            NotionHTTPResponse(data: Data(#"{"message":"rate limited"}"#.utf8), statusCode: 429, retryAfterSeconds: 0.02),
            NotionHTTPResponse(data: Data(), statusCode: 200, retryAfterSeconds: nil),
        ])
        let service = NotionExportService(
            config: NotionExportConfig(
                token: "secret",
                parentPageID: "parent",
                maxBlocksPerRequest: 5,
                requestDelayNanoseconds: 0,
                maxRateLimitRetries: 2
            ),
            transport: transport
        )
        let meeting = makeMeeting()
        let result = try await service.export(
            meeting: meeting,
            summary: nil,
            transcript: makeTranscript(meeting: meeting, segmentCount: 6),
            speakers: nil
        )
        #expect(result.pageID == "page-123")
        #expect(result.appendedBatches == 1)
        #expect(transport.recordedRequests().count == 4)
    }

    @Test func partialFailureIncludesCreatedPageURL() async {
        let transport = MockNotionTransport(responses: [
            pageResponse(),
            (Data(#"{"message":"server error"}"#.utf8), 500),
        ])
        let service = NotionExportService(
            config: NotionExportConfig(
                token: "secret",
                parentPageID: "parent",
                maxBlocksPerRequest: 5,
                requestDelayNanoseconds: 0
            ),
            transport: transport
        )
        let meeting = makeMeeting()
        do {
            _ = try await service.export(
                meeting: meeting,
                summary: nil,
                transcript: makeTranscript(meeting: meeting, segmentCount: 6),
                speakers: nil
            )
            Issue.record("expected partialFailure")
        } catch let error as NotionExportError {
            if case .partialFailure(let pageURL, let appendedBatches, _) = error {
                #expect(pageURL.absoluteString == "https://www.notion.so/page-123")
                #expect(appendedBatches == 0)
                #expect(error.errorDescription?.contains("https://www.notion.so/page-123") == true)
            } else {
                Issue.record("unexpected error: \(error)")
            }
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test func honorsTaskCancellationBetweenBatches() async {
        let transport = MockNotionTransport(
            responses: [pageResponse()] + Array(repeating: (Data(), 200), count: 10)
        )
        let service = NotionExportService(
            config: NotionExportConfig(
                token: "secret",
                parentPageID: "parent",
                maxBlocksPerRequest: 2,
                requestDelayNanoseconds: 200_000_000
            ),
            transport: transport
        )
        let meeting = makeMeeting()
        let task = Task {
            try await service.export(
                meeting: meeting,
                summary: nil,
                transcript: makeTranscript(meeting: meeting, segmentCount: 10),
                speakers: nil
            )
        }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()

        do {
            _ = try await task.value
            Issue.record("expected CancellationError")
        } catch is CancellationError {
            // expected
        } catch {
            Issue.record("unexpected error: \(error)")
        }
        #expect(transport.recordedRequests().count <= 2)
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
        let timestamp: Date
    }

    private let lock = NSLock()
    private var requests: [Recorded] = []
    private var responses: [NotionHTTPResponse]

    init(responses: [(Data, Int)]) {
        self.responses = responses.map { NotionHTTPResponse(data: $0.0, statusCode: $0.1) }
    }

    init(headerResponses: [NotionHTTPResponse]) {
        self.responses = headerResponses
    }

    func send(_ request: URLRequest) async throws -> (data: Data, statusCode: Int) {
        let response = try await sendWithHeaders(request)
        return (response.data, response.statusCode)
    }

    func sendWithHeaders(_ request: URLRequest) async throws -> NotionHTTPResponse {
        let response = lock.withLock { () -> NotionHTTPResponse? in
            requests.append(Recorded(request: request, timestamp: Date()))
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
