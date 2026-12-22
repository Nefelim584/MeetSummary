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

    @Test func chatRejectsEmptyCompletionWithoutRetry() async {
        let recorder = RequestRecorder()
        let client = LLMClient(
            config: testLLMConfig(),
            transport: { request in
                recorder.record(request)
                return llmResponse(#"{"choices":[]}"#)
            }
        )

        do {
            _ = try await client.chat(prompt: "hello")
            Issue.record("expected an empty-response error")
        } catch let error as LLMClientError {
            #expect(error == .emptyResponse)
        } catch {
            Issue.record("unexpected error: \(error)")
        }
        #expect(recorder.requests.count == 1)
    }

    @Test func chatRejectsMalformedPayloadWithoutRetry() async {
        let recorder = RequestRecorder()
        let client = LLMClient(
            config: testLLMConfig(),
            transport: { request in
                recorder.record(request)
                return llmResponse(#"{"choices":"nope"}"#)
            }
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
        #expect(recorder.requests.count == 1)
    }

    @Test func chatPropagatesCancellationErrorWithoutWrappingOrRetry() async {
        let recorder = RequestRecorder()
        let client = LLMClient(
            config: testLLMConfig(),
            transport: { request in
                recorder.record(request)
                throw CancellationError()
            }
        )

        do {
            _ = try await client.chat(prompt: "hello")
            Issue.record("expected CancellationError")
        } catch is CancellationError {
            // expected
        } catch {
            Issue.record("expected CancellationError, got \(error)")
        }
        #expect(recorder.requests.count == 1)
    }

    @Test func chatPropagatesURLErrorCancelledWithoutWrappingOrRetry() async {
        let recorder = RequestRecorder()
        let client = LLMClient(
            config: testLLMConfig(),
            transport: { request in
                recorder.record(request)
                throw URLError(.cancelled)
            }
        )

        do {
            _ = try await client.chat(prompt: "hello")
            Issue.record("expected URLError.cancelled")
        } catch let error as URLError {
            #expect(error.code == .cancelled)
        } catch {
            Issue.record("expected URLError(.cancelled), got \(error)")
        }
        #expect(recorder.requests.count == 1)
    }

    @Test func chatConvertsURLErrorCancelledToCancellationErrorWhenTaskCancelled() async {
        let recorder = RequestRecorder()
        let client = LLMClient(
            config: testLLMConfig(),
            transport: { request in
                recorder.record(request)
                try await Task.sleep(for: .seconds(5))
                return llmResponse(#"{"choices":[{"message":{"content":"ok"}}]}"#)
            }
        )

        let task = Task {
            try await client.chat(prompt: "hello")
        }
        try? await Task.sleep(for: .milliseconds(30))
        task.cancel()

        do {
            _ = try await task.value
            Issue.record("expected CancellationError")
        } catch is CancellationError {
            // expected
        } catch {
            Issue.record("expected CancellationError, got \(error)")
        }
        #expect(recorder.requests.count <= 1)
    }

    @Test func chatDoesNotRetryOnTimeout() async {
        let recorder = RequestRecorder()
        let client = LLMClient(
            config: testLLMConfig(),
            transport: { request in
                recorder.record(request)
                throw URLError(.timedOut)
            }
        )

        do {
            _ = try await client.chat(prompt: "hello", timeout: 900)
            Issue.record("expected timeout transport error")
        } catch let error as LLMClientError {
            if case .transport = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        } catch {
            Issue.record("unexpected error: \(error)")
        }
        #expect(recorder.requests.count == 1)
    }

    @Test func chatRetriesOnceOnTransient503ThenSucceeds() async throws {
        let recorder = RequestRecorder()
        let client = LLMClient(
            config: testLLMConfig(),
            transport: { request in
                recorder.record(request)
                if recorder.requests.count == 1 {
                    return llmResponse("loading model", status: 503)
                }
                return llmResponse(#"{"choices":[{"message":{"content":"ready"}}]}"#)
            }
        )

        let result = try await client.chat(prompt: "hello")
        #expect(result.text == "ready")
        #expect(recorder.requests.count == 2)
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
