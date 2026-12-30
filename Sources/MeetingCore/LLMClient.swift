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

    public let retryAfter: String?

    public init(data: Data, statusCode: Int, retryAfter: String? = nil) {
        self.data = data
        self.statusCode = statusCode
        self.retryAfter = retryAfter
    }
}

public typealias LLMTransport = @Sendable (URLRequest) async throws -> LLMHTTPResponse

public protocol LLMCompleting: Sendable {
    var config: LLMConfig { get }
    func chat(messages: [LLMMessage], maxTokens: Int, temperature: Double,
              timeout: TimeInterval) async throws -> LLMChatResult
}

private final class NoLLMRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public struct LLMClient: LLMCompleting {
    public let config: LLMConfig
    private let transport: LLMTransport
    private let provider: any LLMProvider
    private static let session: URLSession = {
        let options = URLSessionConfiguration.ephemeral
        options.urlCache = nil
        options.httpCookieStorage = nil
        options.urlCredentialStorage = nil
        return URLSession(configuration: options, delegate: NoLLMRedirects(), delegateQueue: nil)
    }()

    public init(config: LLMConfig, transport: LLMTransport? = nil) {
        self.config = config
        provider = config.profile.kind == .anthropic ? AnthropicLLMClient() : OpenAICompatibleLLMClient()
        self.transport = transport ?? { request in
            let (data, response) = try await Self.session.data(for: request)
            let http = response as? HTTPURLResponse
            return LLMHTTPResponse(data: data, statusCode: http?.statusCode ?? 0,
                                   retryAfter: http?.value(forHTTPHeaderField: "Retry-After"))
        }
    }

    private func request(url: URL, timeout: TimeInterval) throws -> URLRequest {
        if config.isManaged, !LLMConfig.isLoopbackHost(config.host) {
            throw LLMConfigError.nonLoopbackHost(config.host)
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        let credentials = config.credentials
        for (name, value) in credentials.extraHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }
        switch config.profile.authMode {
        case .none: break
        case .bearer:
            request.setValue("Bearer \(credentials.apiKey)", forHTTPHeaderField: "Authorization")
        case .customHeader:
            request.setValue(credentials.apiKey, forHTTPHeaderField: config.profile.authHeader)
        }
        if config.profile.kind == .anthropic {
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        }
        return request
    }

    public func health(timeout: TimeInterval = 2) async -> LLMHealth {
        do {
            let request = try request(url: config.modelsURL, timeout: timeout)
            let response = try await send(request)
            let decoder = JSONDecoder()
            if config.profile.kind == .ollamaNative {
                let payload = try decoder.decode(OllamaModels.self, from: response.data)
                return .up(models: payload.models.map(\.name))
            }
            let payload = try decoder.decode(ModelsResponse.self, from: response.data)
            return .up(models: payload.data.map(\.id))
        } catch is DecodingError {
            return .down(reason: "Invalid model list. Check the provider and API base URL.")
        } catch {
            return .down(reason: error.localizedDescription)
        }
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
        try Task.checkCancellation()
        let model = config.isManaged ? "local" : config.profile.modelID
        guard !model.isEmpty else { throw LLMConfigError.provider("Choose an LLM model first.") }
        var request = try request(url: config.chatCompletionsURL, timeout: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try provider.body(model: model, messages: messages,
                                             maxTokens: maxTokens, temperature: temperature)
        let start = Date()
        let response = try await send(request)
        do {
            let (text, tokens) = try provider.decode(response.data)
            guard !text.isEmpty else { throw LLMClientError.emptyResponse }
            return LLMChatResult(text: text, elapsedSeconds: Date().timeIntervalSince(start),
                                 completionTokens: tokens)
        } catch is DecodingError {
            throw LLMClientError.decoding("unexpected completion payload")
        }
    }

    private func send(_ request: URLRequest) async throws -> LLMHTTPResponse {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            let response: LLMHTTPResponse
            do {
                response = try await transport(request)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw Task.isCancelled ? CancellationError() : URLError(.cancelled)
            } catch {
                try Task.checkCancellation()
                let code = (error as? URLError)?.code
                if attempt == 0, code == .cannotConnectToHost || code == .networkConnectionLost {
                    attempt += 1
                    try await Task.sleep(for: .milliseconds(200))
                    continue
                }
                throw LLMClientError.transport(code == .timedOut ? "Request timed out" : "Cannot reach LLM endpoint")
            }
            let status = response.statusCode
            if (200..<300).contains(status) { return response }
            if [429, 502, 503, 504].contains(status), attempt < 2 {
                let delay = Self.retryDelay(response.retryAfter) ?? (0.25 * pow(2, Double(attempt)))
                if delay <= 10 {
                    attempt += 1
                    try await Task.sleep(for: .seconds(delay))
                    continue
                }
            }
            // Never propagate provider response bodies: they may echo headers or prompts.
            let reason = switch status {
            case 401, 403: "Check the API key and model access."
            case 404: "Check the API base URL and model ID."
            case 400, 413: "Invalid request or context limit exceeded. Check the model and context size."
            case 429: "Rate limited. Try again later."
            case 300..<400: "Redirect refused. Use the final API URL."
            default: "LLM service unavailable."
            }
            throw LLMClientError.httpStatus(status, reason)
        }
    }

    private static func retryDelay(_ value: String?) -> Double? {
        guard let value else { return nil }
        if let seconds = Double(value), seconds >= 0 { return seconds }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value).map { max(0, $0.timeIntervalSinceNow) }
    }
}

private protocol LLMProvider: Sendable {
    func body(model: String, messages: [LLMMessage], maxTokens: Int, temperature: Double) throws -> Data
    func decode(_ data: Data) throws -> (String, Int?)
}

private struct OpenAICompatibleLLMClient: LLMProvider {
    func body(model: String, messages: [LLMMessage], maxTokens: Int, temperature: Double) throws -> Data {
        try JSONEncoder().encode(ChatRequest(model: model, messages: messages, temperature: temperature,
                                             maxTokens: maxTokens, stream: false))
    }

    func decode(_ data: Data) throws -> (String, Int?) {
        let result = try JSONDecoder().decode(ChatResponse.self, from: data)
        return (result.choices.first?.message.content ?? "", result.usage?.completionTokens)
    }
}

private struct AnthropicLLMClient: LLMProvider {
    private struct Request: Encodable {
        let model: String
        let system: String?
        let messages: [LLMMessage]
        let max_tokens: Int
        let temperature: Double
    }

    private struct Response: Decodable {
        struct Block: Decodable { let type: String; let text: String? }
        struct Usage: Decodable { let output_tokens: Int? }
        let content: [Block]
        let usage: Usage?
    }

    func body(model: String, messages: [LLMMessage], maxTokens: Int, temperature: Double) throws -> Data {
        let system = messages.filter { $0.role == "system" }.map(\.content).joined(separator: "\n")
        return try JSONEncoder().encode(Request(
            model: model, system: system.isEmpty ? nil : system,
            messages: messages.filter { $0.role != "system" }, max_tokens: maxTokens, temperature: temperature
        ))
    }

    func decode(_ data: Data) throws -> (String, Int?) {
        let result = try JSONDecoder().decode(Response.self, from: data)
        let text = result.content.compactMap { $0.type == "text" ? $0.text : nil }.joined()
        return (text, result.usage?.output_tokens)
    }
}

private struct OllamaModels: Decodable {
    struct Model: Decodable { let name: String }
    let models: [Model]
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
