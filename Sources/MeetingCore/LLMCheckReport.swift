import Foundation

public struct LLMCheckReport: Codable, Sendable, Equatable {
    public let url: String
    public let running: Bool
    public let models: [String]
    public let startedByCLI: Bool
    public let response: String?
    public let elapsedSeconds: Double?
    public let completionTokens: Int?
    public let tokensPerSecond: Double?
    public let error: String?

    public init(
        url: String,
        running: Bool,
        models: [String],
        startedByCLI: Bool,
        response: String?,
        elapsedSeconds: Double?,
        completionTokens: Int?,
        tokensPerSecond: Double?,
        error: String?
    ) {
        self.url = url
        self.running = running
        self.models = models
        self.startedByCLI = startedByCLI
        self.response = response
        self.elapsedSeconds = elapsedSeconds
        self.completionTokens = completionTokens
        self.tokensPerSecond = tokensPerSecond
        self.error = error
    }
}
