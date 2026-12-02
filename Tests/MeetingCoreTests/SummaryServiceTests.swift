import Foundation
@testable import MeetingCore
import Testing

@Suite("Summary service")
struct SummaryServiceTests {
    @Test func singlePassWritesStructuredSummary() async throws {
        let fixture = SummaryFixture(turnTexts: ["Alice reviewed the plan and agreed to proceed."])
        let stub = SummaryLLMStub(responses: [validSummaryJSON(timestamp: "00:00:00")])
        let service = SummaryService(client: summaryClient(stub: stub))

        let result = try await service.summarize(
            meeting: fixture.meeting,
            transcript: fixture.transcript,
            speakers: fixture.registry
        )

        #expect(!result.summary.fallback)
        #expect(result.summary.summary.contains("Alice"))
        #expect(result.summary.actionItems.count == 1)
        #expect(result.summary.chunkCount == 1)
        #expect(result.usage.requests == 1)
        #expect(await stub.requests.count == 1)
    }

    @Test func repairsInvalidJSONOnce() async throws {
        let fixture = SummaryFixture(turnTexts: ["Alice reviewed the plan."])
        let stub = SummaryLLMStub(responses: [
            "I cannot return JSON.",
            validSummaryJSON(timestamp: "00:00:00"),
        ])
        let service = SummaryService(client: summaryClient(stub: stub))

        let result = try await service.summarize(
            meeting: fixture.meeting,
            transcript: fixture.transcript,
            speakers: fixture.registry
        )

        #expect(!result.summary.fallback)
        #expect(result.usage.requests == 2)
        #expect(await stub.requests.count == 2)
    }

    @Test func fallsBackAfterTwoInvalidResponses() async throws {
        let fixture = SummaryFixture(turnTexts: ["Alice reviewed the plan."])
        let stub = SummaryLLMStub(responses: ["not json at all"])
        let service = SummaryService(client: summaryClient(stub: stub))

        let result = try await service.summarize(
            meeting: fixture.meeting,
            transcript: fixture.transcript,
            speakers: fixture.registry
        )

        #expect(result.summary.fallback)
        #expect(result.summary.summary == "not json at all")
        #expect(!result.summary.warnings.isEmpty)
        #expect(result.usage.requests == 2)
    }

    @Test func mapReduceUsesOneRequestPerChunkPlusFinal() async throws {
        let texts = (0..<10).map { "Turn \($0) " + String(repeating: "a", count: 200) }
        let fixture = SummaryFixture(turnTexts: texts)
        let plan = SummaryTranscript.plan(
            transcript: fixture.transcript,
            speakers: fixture.registry,
            targetChunkTokens: 512,
            overlapTurns: 1
        )
        #expect(plan.chunks.count > 1)

        let responses = Array(repeating: "evidence note", count: plan.chunks.count)
            + [validSummaryJSON(timestamp: "00:00:00")]
        let stub = SummaryLLMStub(responses: responses)
        let service = SummaryService(client: summaryClient(stub: stub))
        let result = try await service.summarize(
            meeting: fixture.meeting,
            transcript: fixture.transcript,
            speakers: fixture.registry,
            options: SummaryOptions(targetChunkTokens: 512, overlapTurns: 1)
        )

        #expect(result.plan.isMapReduce)
        #expect(result.usage.requests == plan.chunks.count + 1)
        #expect(await stub.requests.count == plan.chunks.count + 1)
        #expect(!result.summary.fallback)
    }

    @Test func emptyTranscriptFailsWithoutCallingLLM() async {
        let fixture = SummaryFixture(turnTexts: [])
        let stub = SummaryLLMStub(responses: [validSummaryJSON()])
        let service = SummaryService(client: summaryClient(stub: stub))

        do {
            _ = try await service.summarize(
                meeting: fixture.meeting,
                transcript: fixture.transcript,
                speakers: fixture.registry
            )
            Issue.record("expected empty transcript error")
        } catch let error as SummaryServiceError {
            if case .emptyTranscript = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        } catch {
            Issue.record("unexpected error: \(error)")
        }
        #expect(await stub.requests.isEmpty)
    }

    @Test func clientTimeoutIsSurfaced() async {
        let stub = SummaryLLMStub(failure: URLError(.timedOut))
        let client = summaryClient(stub: stub)
        do {
            _ = try await client.chat(prompt: "hello", timeout: 0.01)
            Issue.record("expected timeout error")
        } catch let error as LLMClientError {
            if case .transport = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        } catch {
            Issue.record("unexpected error: \(error)")
        }
        #expect(await stub.requests.count == 2)
    }
}
