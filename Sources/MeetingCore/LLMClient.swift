import Foundation

public enum LLMHealth: Sendable, Equatable {
    case up(models: [String])
    case down(reason: String)

    public var isUp: Bool {
        if case .up = self { return true }
        return false
    }

    public var models: [String] {
        if case .up(let models) = self { return models }
        return []
    }

    public var reason: String? {
        if case .down(let reason) = self { return reason }
        return nil
    }
}

public enum LLMClientError: Error, Sendable, Equatable, LocalizedError {
    case transport(String)
    case httpStatus(Int, String)
    case decoding(String)
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case .transport(let message):
            return "Transport error: \(message)"
        case .httpStatus(let code, let body):
            return "HTTP \(code): \(body)"
        case .decoding(let message):
            return "Invalid LLM response: \(message)"
        case .emptyResponse:
            return "LLM returned an empty response"
        }
    }
}

public struct LLMMessage: Codable, Sendable, Equatable {
    public let role: String
    public let content: String

    public init(role: String, content: String) {
        self.role = role
        self.content = content
    }
}

public struct LLMChatResult: Sendable, Equatable {
    public let text: String
    public let elapsedSeconds: TimeInterval
    public let completionTokens: Int?

    public init(text: String, elapsedSeconds: TimeInterval, completionTokens: Int?) {
        self.text = text
        self.elapsedSeconds = elapsedSeconds
        self.completionTokens = completionTokens
    }

    public var tokensPerSecond: Double? {
        guard let completionTokens, completionTokens > 0, elapsedSeconds > 0 else { return nil }
        return Double(completionTokens) / elapsedSeconds
    }
}

public struct LLMHTTPResponse: Sendable, Equatable {
    public let data: Data
    public let statusCode: Int

    public init(data: Data, statusCode: Int) {
        self.data = data
        self.statusCode = statusCode
    }
}

public typealias LLMTransport = @Sendable (URLRequest) async throws -> LLMHTTPResponse

public struct LLMClient: Sendable {
    public let config: LLMConfig
    private let transport: LLMTransport

    public init(config: LLMConfig, transport: LLMTransport? = nil) {
        self.config = config
        self.transport = transport ?? { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            return LLMHTTPResponse(
                data: data,
                statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0
            )
        }
    }

    public func health(timeout: TimeInterval = 2) async -> LLMHealth {
        var request = URLRequest(url: config.modelsURL)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout

        let response: LLMHTTPResponse
        do {
            response = try await transport(request)
        } catch {
            return .down(reason: error.localizedDescription)
        }
        guard response.statusCode != 0 else {
            return .down(reason: "non-HTTP response")
        }
        guard (200..<300).contains(response.statusCode) else {
            return .down(reason: "HTTP \(response.statusCode)")
        }
        guard let models = try? JSONDecoder().decode(ModelsResponse.self, from: response.data) else {
            return .down(reason: "invalid /v1/models payload")
        }
        return .up(models: models.data.map(\.id))
    }

    public func chat(
        prompt: String,
        maxTokens: Int = 128,
        temperature: Double = 0.2,
        timeout: TimeInterval = 180
    ) async throws -> LLMChatResult {
        try await chat(
            messages: [LLMMessage(role: "user", content: prompt)],
            maxTokens: maxTokens,
            temperature: temperature,
            timeout: timeout
        )
    }

    public func chat(
        messages: [LLMMessage],
        maxTokens: Int = 128,
        temperature: Double = 0.2,
        timeout: TimeInterval = 180
    ) async throws -> LLMChatResult {
        var lastError: Error?
        for attempt in 0..<2 {
            try Task.checkCancellation()
            do {
                return try await chatOnce(
                    messages: messages,
                    maxTokens: maxTokens,
                    temperature: temperature,
                    timeout: timeout
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw Task.isCancelled ? CancellationError() : error
            } catch let error as URLError where error.code == .timedOut {
                throw LLMClientError.transport(error.localizedDescription)
            } catch let error as LLMClientError {
                lastError = error
                guard attempt == 0, Self.shouldRetry(error) else {
                    throw error
                }
                try await Task.sleep(for: .milliseconds(200))
            } catch {
                lastError = error
                guard attempt == 0 else {
                    throw LLMClientError.transport(error.localizedDescription)
                }
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        throw LLMClientError.transport(lastError?.localizedDescription ?? "chat failed")
    }

    private static func shouldRetry(_ error: LLMClientError) -> Bool {
        switch error {
        case .transport:
            return true
        case .httpStatus(let code, _):
            return code >= 500
        case .decoding, .emptyResponse:
            return false
        }
    }

    private func chatOnce(
        messages: [LLMMessage],
        maxTokens: Int,
        temperature: Double,
        timeout: TimeInterval
    ) async throws -> LLMChatResult {
        try Task.checkCancellation()
        let body = ChatRequest(
            model: "local",
            messages: messages,
            temperature: temperature,
            maxTokens: maxTokens,
            stream: false
        )

        var request = URLRequest(url: config.chatCompletionsURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = timeout
        do {
            request.httpBody = try JSONEncoder().encode(body)
        } catch {
            throw LLMClientError.decoding(error.localizedDescription)
        }

        let start = Date()
        let response: LLMHTTPResponse
        do {
            response = try await transport(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw Task.isCancelled ? CancellationError() : error
        } catch let error as URLError where error.code == .timedOut {
            throw error
        } catch {
            throw LLMClientError.transport(error.localizedDescription)
        }
        let elapsed = Date().timeIntervalSince(start)

        guard response.statusCode != 0 else {
            throw LLMClientError.transport("non-HTTP response")
        }
        guard (200..<300).contains(response.statusCode) else {
            throw LLMClientError.httpStatus(
                response.statusCode,
                Self.truncated(String(decoding: response.data, as: UTF8.self))
            )
        }
        guard let decoded = try? JSONDecoder().decode(ChatResponse.self, from: response.data) else {
            throw LLMClientError.decoding("unexpected chat completion payload")
        }
        guard let text = decoded.choices.first?.message.content, !text.isEmpty else {
            throw LLMClientError.emptyResponse
        }

        return LLMChatResult(
            text: text,
            elapsedSeconds: elapsed,
            completionTokens: decoded.usage?.completionTokens
        )
    }

    private static func truncated(_ text: String, limit: Int = 400) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "…"
    }
}

private struct ModelsResponse: Decodable {
    struct Model: Decodable {
        let id: String
    }

    let data: [Model]
}

private struct ChatRequest: Encodable {
    let model: String
    let messages: [LLMMessage]
    let temperature: Double
    let maxTokens: Int
    let stream: Bool

    enum CodingKeys: String, CodingKey {
        case model
        case messages
        case temperature
        case maxTokens = "max_tokens"
        case stream
    }
}

private struct ChatResponse: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable {
            let content: String?
        }

        let message: Message
    }

    struct Usage: Decodable {
        let completionTokens: Int?

        enum CodingKeys: String, CodingKey {
            case completionTokens = "completion_tokens"
        }
    }

    let choices: [Choice]
    let usage: Usage?
}
