import Foundation
import MeetingCore
import Testing

@Suite("LLM client")
struct LLMClientTests {
    @Test func healthParsesModels() async {
        let recorder = RequestRecorder()
        let client = LLMClient(
            config: testLLMConfig(),
            transport: { request in
                recorder.record(request)
                return llmResponse(#"{"data":[{"id":"m1"},{"id":"m2"}]}"#)
            }
        )

        let health = await client.health()
        #expect(health == .up(models: ["m1", "m2"]))
        #expect(recorder.requests.first?.url == testLLMConfig().modelsURL)
        #expect(recorder.requests.first?.httpMethod == "GET")
    }

    @Test func healthReportsHTTPFailure() async {
        let client = LLMClient(
            config: testLLMConfig(),
            transport: { _ in llmResponse("down", status: 503) }
        )
        #expect(await client.health() == .down(reason: "HTTP 503"))
    }

    @Test func healthReportsTransportFailure() async {
        let client = LLMClient(
            config: testLLMConfig(),
            transport: { _ in throw URLError(.cannotConnectToHost) }
        )
        #expect(!(await client.health()).isUp)
    }

    @Test func healthReportsInvalidPayload() async {
        let client = LLMClient(
            config: testLLMConfig(),
            transport: { _ in llmResponse("not json") }
        )
        #expect(!(await client.health()).isUp)
    }

    @Test func chatSendsPromptAndParsesUsage() async throws {
        let recorder = RequestRecorder()
        let client = LLMClient(
            config: testLLMConfig(),
            transport: { request in
                recorder.record(request)
                return llmResponse(
                    #"{"choices":[{"message":{"content":"ok"}}],"usage":{"completion_tokens":2}}"#
                )
            }
        )

        let result = try await client.chat(prompt: "hello", maxTokens: 10)
        #expect(result.text == "ok")
        #expect(result.completionTokens == 2)
        #expect((result.tokensPerSecond ?? 0) > 0)

        let request = try #require(recorder.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url == testLLMConfig().chatCompletionsURL)

        let body = try #require(request.httpBody)
        let raw = try JSONSerialization.jsonObject(with: body)
        let object = try #require(raw as? [String: Any])
        #expect(object["max_tokens"] as? Int == 10)
        #expect(object["stream"] as? Bool == false)
        let messages = try #require(object["messages"] as? [[String: Any]])
        #expect(messages.first?["role"] as? String == "user")
        #expect(messages.first?["content"] as? String == "hello")
    }

    @Test func chatReportsHTTPFailure() async {
        let client = LLMClient(
            config: testLLMConfig(),
            transport: { _ in llmResponse("bad request", status: 503) }
        )

        do {
            _ = try await client.chat(prompt: "hello")
            Issue.record("expected an HTTP error")
        } catch let error as LLMClientError {
            if case .httpStatus(let code, let body) = error {
                #expect(code == 503)
                #expect(body == "bad request")
            } else {
                Issue.record("unexpected error: \(error)")
            }
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test func chatRejectsEmptyCompletion() async {
        let client = LLMClient(
            config: testLLMConfig(),
            transport: { _ in llmResponse(#"{"choices":[]}"#) }
        )

        do {
            _ = try await client.chat(prompt: "hello")
            Issue.record("expected an empty-response error")
        } catch let error as LLMClientError {
            #expect(error == .emptyResponse)
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test func chatRejectsMalformedPayload() async {
        let client = LLMClient(
            config: testLLMConfig(),
            transport: { _ in llmResponse(#"{"choices":"nope"}"#) }
        )

        do {
            _ = try await client.chat(prompt: "hello")
            Issue.record("expected a decoding error")
        } catch let error as LLMClientError {
            if case .decoding = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }
}

private func testLLMConfig() -> LLMConfig {
    LLMConfig(
        executable: URL(fileURLWithPath: "/bin/echo"),
        modelPath: URL(fileURLWithPath: "/tmp/meetsummary-test-model.gguf")
    )
}

private func llmResponse(_ body: String, status: Int = 200) -> LLMHTTPResponse {
    LLMHTTPResponse(data: Data(body.utf8), statusCode: status)
}

private final class RequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URLRequest] = []

    func record(_ request: URLRequest) {
        lock.lock()
        storage.append(request)
        lock.unlock()
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
