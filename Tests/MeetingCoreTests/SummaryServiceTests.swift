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

    @Test func clientTimeoutIsSurfacedWithoutRetry() async {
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
        #expect(await stub.requests.count == 1)
    }

    @Test func finalPassPropagatesTransportFailureInsteadOfEmptyFallback() async {
        let fixture = SummaryFixture(turnTexts: ["Alice reviewed the plan."])
        let stub = SummaryLLMStub(failure: URLError(.cannotConnectToHost))
        let service = SummaryService(client: summaryClient(stub: stub))

        do {
            _ = try await service.summarize(
                meeting: fixture.meeting,
                transcript: fixture.transcript,
                speakers: fixture.registry
            )
            Issue.record("expected transport error, not empty fallback summary")
        } catch let error as LLMClientError {
            if case .transport = error {
                // expected
            } else {
                Issue.record("unexpected LLMClientError: \(error)")
            }
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test func finalPassPropagatesCancellationError() async {
        let fixture = SummaryFixture(turnTexts: ["Alice reviewed the plan."])
        let stub = SummaryLLMStub(failure: CancellationError())
        let service = SummaryService(client: summaryClient(stub: stub))

        do {
            _ = try await service.summarize(
                meeting: fixture.meeting,
                transcript: fixture.transcript,
                speakers: fixture.registry
            )
            Issue.record("expected CancellationError")
        } catch is CancellationError {
            // expected
        } catch {
            Issue.record("expected CancellationError, got \(error)")
        }
        #expect(await stub.requests.count == 1)
    }

    @Test func finalPassPropagatesHTTPFailureInsteadOfEmptyFallback() async {
        let fixture = SummaryFixture(turnTexts: ["Alice reviewed the plan."])
        let client = LLMClient(config: summaryLLMConfig()) { _ in
            LLMHTTPResponse(data: Data("context length exceeded".utf8), statusCode: 400)
        }
        let service = SummaryService(client: client)

        do {
            _ = try await service.summarize(
                meeting: fixture.meeting,
                transcript: fixture.transcript,
                speakers: fixture.registry
            )
            Issue.record("expected HTTP 400 error")
        } catch let error as LLMClientError {
            if case .httpStatus(let code, _) = error {
                #expect(code == 400)
            } else {
                Issue.record("unexpected LLMClientError: \(error)")
            }
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test func summarizeDerivesChunkBudgetFromClientContextSize() async throws {
        // Russian turns (~400 Cyrillic chars each -> ~200 tokens/turn)
        let texts = (0..<12).map { "Обсуждение пункта \($0): " + String(repeating: "б", count: 380) }
        let fixture = SummaryFixture(turnTexts: texts)
        let smallConfig = LLMConfig(
            executable: URL(fileURLWithPath: "/bin/echo"),
            contextSize: 4_096,
            modelPath: URL(fileURLWithPath: "/tmp/summary-test-model.gguf")
        )
        let stub = SummaryLLMStub(responses: [
            "Заметка по части 1",
            "Заметка по части 2",
            "Заметка по части 3",
            validSummaryJSON(timestamp: "00:00:00"),
        ])
        let client = LLMClient(config: smallConfig) { request in
            try await stub.respond(request)
        }
        let service = SummaryService(client: client)
        let plan = service.plan(
            meeting: fixture.meeting,
            transcript: fixture.transcript,
            speakers: fixture.registry
        )
        #expect(plan.isMapReduce)
        #expect(plan.chunks.count > 1)

        let result = try await service.summarize(
            meeting: fixture.meeting,
            transcript: fixture.transcript,
            speakers: fixture.registry
        )
        #expect(!result.summary.fallback)
        #expect(result.plan.chunks.count == plan.chunks.count)
    }

    @Test func capEvidenceEnforcesTokenBudgetForCyrillicNotes() async throws {
        let texts = (0..<6).map { "Реплика \($0): " + String(repeating: "в", count: 400) }
        let fixture = SummaryFixture(turnTexts: texts)
        let longRussianNote = String(repeating: "Итоги обсуждения архитектуры. ", count: 120)
        let responses = Array(repeating: longRussianNote, count: 4)
            + [validSummaryJSON(timestamp: "00:00:00")]
        let stub = SummaryLLMStub(responses: responses)
        let service = SummaryService(client: summaryClient(stub: stub))

        let options = SummaryOptions(
            targetChunkTokens: 512,
            overlapTurns: 0,
            maxEvidenceTokens: 120
        )
        let result = try await service.summarize(
            meeting: fixture.meeting,
            transcript: fixture.transcript,
            speakers: fixture.registry,
            options: options
        )
        #expect(!result.summary.fallback)

        let requests = await stub.requests
        let finalBody = try #require(requests.last?.httpBody)
        let raw = try JSONSerialization.jsonObject(with: finalBody) as? [String: Any]
        let messages = try #require(raw?["messages"] as? [[String: Any]])
        let userContent = try #require(messages.last?["content"] as? String)
        // Prompt boilerplate is ~180 tokens; capped evidence must keep total well under 400 tokens
        // (uncapped 4 Russian notes would be ~7,200 tokens).
        #expect(SummaryTranscript.estimateTokens(userContent) < 400)
    }
}
