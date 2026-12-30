import ArgumentParser
import Foundation
import MeetingCore

struct LLMArguments: ParsableArguments {
    @Option(help: "Provider: local (default), openai, openai-compatible, anthropic, or ollama.")
    var provider: String?

    @Option(help: "Model ID for the selected provider.")
    var model: String?

    @Option(name: .customLong("llm-url"), help: "API base URL, optionally ending in /v1.")
    var url: String?

    @Option(name: .customLong("api-key-env"), help: "Name of an environment variable holding the API key.")
    var keyVariable: String?

    @Option(help: "Send the API key in this header instead of Authorization: Bearer.")
    var authHeader: String?

    @Option(help: "Context window in tokens (minimum 2048).")
    var context: Int?

    @Flag(name: .customLong("allow-remote-llm"), help: "Allow sending text to the selected non-loopback provider.")
    var allowRemote = false

    @Flag(name: .customLong("allow-insecure-http"), help: "Allow plaintext HTTP on a trusted private network. Keys and text are unencrypted.")
    var insecure = false

    func resolve(base: LLMConfig, completion: Bool) throws -> LLMConfig {
        if let context, !(2048...2_000_000).contains(context) {
            throw ValidationError("--context must be between 2048 and 2000000.")
        }
        let local = context.map { base.withContextSize($0) } ?? base
        let kind: LLMProviderKind
        let endpoint: String
        switch provider?.lowercased() ?? (url == nil ? "local" : "openai-compatible") {
        case "local":
            guard url == nil, model == nil, keyVariable == nil, authHeader == nil, !insecure else {
                throw ValidationError("Select an external --provider or supply --llm-url for model and authentication options.")
            }
            return local
        case "openai", "openai-compatible":
            kind = .openAICompatible
            if provider?.lowercased() == "openai-compatible", url == nil {
                throw ValidationError("Specify --llm-url for an OpenAI-compatible server.")
            }
            endpoint = url ?? "https://api.openai.com/v1"
        case "anthropic":
            kind = .anthropic
            endpoint = url ?? "https://api.anthropic.com/v1"
        case "ollama":
            kind = .ollamaNative
            endpoint = url ?? "http://127.0.0.1:11434"
        default:
            throw ValidationError("Unknown LLM provider. Choose local, openai, openai-compatible, anthropic, or ollama.")
        }
        if authHeader != nil, keyVariable == nil || kind == .anthropic {
            throw ValidationError("--auth-header requires --api-key-env and a compatible server.")
        }
        var key = ""
        if let keyVariable {
            guard let value = ProcessInfo.processInfo.environment[keyVariable], !value.isEmpty else {
                throw ValidationError("The API key environment variable is missing or empty.")
            }
            key = value
        }
        if let url, provider == nil, model == nil, keyVariable == nil, !insecure {
            return try local.overridingEndpoint(urlString: url, allowRemote: allowRemote)
        }
        let mode: LLMAuthMode = authHeader != nil ? .customHeader : keyVariable == nil ? .none : .bearer
        let profile = LLMProviderProfile(
            kind: kind, baseURL: endpoint, modelID: model ?? (provider == nil ? "local" : ""),
            contextSize: local.contextSize, authMode: mode, authHeader: authHeader ?? "X-API-Key",
            allowInsecureHTTP: insecure
        )
        return try local.configured(profile: profile, credentials: LLMCredentials(apiKey: key),
                                    allowRemote: allowRemote, requireModel: completion)
    }
}
