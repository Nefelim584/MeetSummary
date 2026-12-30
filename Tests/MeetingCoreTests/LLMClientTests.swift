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
        let health = await client.health()
        #expect(health.reason?.contains("HTTP 503") == true)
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

    @Test(arguments: [LLMAuthMode.none, .bearer, .customHeader])
    func openAIProxyPreservesPrefixModelAndAuth(_ mode: LLMAuthMode) async throws {
        let config = try testLLMConfig().configured(
            profile: LLMProviderProfile(
                kind: .openAICompatible, baseURL: "https://gateway.example/api/v1/",
                modelID: "org/test-model", authMode: mode, authHeader: "X-GPU-Key"
            ),
            credentials: LLMCredentials(
                apiKey: mode == .none ? "" : "synthetic-key", extraHeaders: ["X-Title": "MeetSummary"]
            ),
            allowRemote: true
        )
        let recorder = RequestRecorder()
        let client = LLMClient(config: config) { request in
            recorder.record(request)
            if request.httpMethod == "GET" { return llmResponse(#"{"data":[{"id":"org/test-model"}]}"#) }
            return llmResponse(#"{"choices":[{"message":{"content":"result"}}],"usage":{"completion_tokens":9}}"#)
        }

        #expect(await client.health() == .up(models: ["org/test-model"]))
        let result = try await client.chat(prompt: "Summarize", maxTokens: 50)
        #expect(result.text == "result")
        #expect(result.completionTokens == 9)
        let requests = recorder.requests
        #expect(requests.map { $0.url?.absoluteString } == [
            "https://gateway.example/api/v1/models",
            "https://gateway.example/api/v1/chat/completions",
        ])
        for request in requests {
            #expect(request.value(forHTTPHeaderField: "X-Title") == "MeetSummary")
            #expect(request.value(forHTTPHeaderField: "Authorization") == (mode == .bearer ? "Bearer synthetic-key" : nil))
            #expect(request.value(forHTTPHeaderField: "X-GPU-Key") == (mode == .customHeader ? "synthetic-key" : nil))
        }
        let body = try #require(requests.last?.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["model"] as? String == "org/test-model")
        #expect(json["max_tokens"] as? Int == 50)
        #expect(!String(decoding: body, as: UTF8.self).contains("synthetic-key"))
    }

    @Test func anthropicSeparatesSystemPromptAndDecodesTextBlocks() async throws {
        let config = try testLLMConfig().configured(
            profile: LLMProviderProfile(
                kind: .anthropic, baseURL: "https://api.anthropic.com", modelID: "claude-test"
            ),
            credentials: LLMCredentials(apiKey: "synthetic-key"), allowRemote: true
        )
        let recorder = RequestRecorder()
        let client = LLMClient(config: config) { request in
            recorder.record(request)
            if request.httpMethod == "GET" { return llmResponse(#"{"data":[{"id":"claude-test"}]}"#) }
            return llmResponse("""
                {"content":[{"type":"text","text":"First "},{"type":"thinking","thinking":"not output"},
                {"type":"text","text":"second"}],"usage":{"input_tokens":38,"output_tokens":5}}
                """)
        }
        #expect(await client.health() == .up(models: ["claude-test"]))
        let result = try await client.chat(messages: [
            LLMMessage(role: "system", content: "Return JSON"),
            LLMMessage(role: "user", content: "Meeting text"),
        ], maxTokens: 100)
        #expect(result.text == "First second")
        #expect(result.completionTokens == 5)
        let requests = recorder.requests
        #expect(requests.map { $0.url?.path } == ["/v1/models", "/v1/messages"])
        for request in requests {
            #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
            #expect(request.value(forHTTPHeaderField: "x-api-key") == "synthetic-key")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        }
        let data = try #require(requests.last?.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(body["model"] as? String == "claude-test")
        #expect(body["system"] as? String == "Return JSON")
        #expect(body["max_tokens"] as? Int == 100)
        #expect(body["messages"] as? [[String: String]] == [["role": "user", "content": "Meeting text"]])
    }

    @Test func ollamaUsesNativeDiscoveryAndCompatibleCompletion() async throws {
        let config = try testLLMConfig().configured(profile: LLMProviderProfile(
            kind: .ollamaNative, baseURL: "http://127.0.0.1:11434/v1", modelID: "qwen:4b"
        ))
        let client = LLMClient(config: config) { request in
            switch request.url?.path {
            case "/api/tags": return llmResponse(#"{"models":[{"name":"qwen:4b"}]}"#)
            case "/v1/chat/completions": return llmResponse(#"{"choices":[{"message":{"content":"ok"}}]}"#)
            default: return llmResponse("", status: 404)
            }
        }
        #expect(await client.health().models == ["qwen:4b"])
        #expect(try await client.chat(prompt: "hello").text == "ok")
    }

    @Test(arguments: [429, 502, 503, 504])
    func transientFailuresStopAfterThreeAttempts(_ status: Int) async throws {
        let recorder = RequestRecorder()
        let client = LLMClient(config: testLLMConfig()) { request in
            recorder.record(request)
            return LLMHTTPResponse(data: Data("private provider error".utf8), statusCode: status, retryAfter: "0")
        }
        do {
            _ = try await client.chat(prompt: "test")
            Issue.record("Expected failure after bounded retries")
        } catch let LLMClientError.httpStatus(code, message) {
            #expect(code == status)
            #expect(!message.contains("private provider error"))
        }
        #expect(recorder.requests.count == 3)
    }

    @Test func retryAfterZeroRecoversAndExcessiveDelayDoesNotResubmit() async throws {
        let recorder = RequestRecorder()
        let client = LLMClient(config: testLLMConfig()) { request in
            recorder.record(request)
            switch recorder.requests.count {
            case 1: return LLMHTTPResponse(data: Data(), statusCode: 429, retryAfter: "0")
            case 2: return llmResponse(#"{"choices":[{"message":{"content":"recovered"}}]}"#)
            default: return LLMHTTPResponse(data: Data(), statusCode: 429, retryAfter: "120")
            }
        }
        #expect(try await client.chat(prompt: "first").text == "recovered")
        await #expect(throws: LLMClientError.self) { _ = try await client.chat(prompt: "second") }
        #expect(recorder.requests.count == 3)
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
                #expect(!body.contains("bad request"))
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
