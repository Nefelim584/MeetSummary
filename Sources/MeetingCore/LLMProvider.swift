import Foundation

public enum LLMProviderKind: String, Codable, CaseIterable, Sendable {
    case localManaged, openAICompatible, anthropic, ollamaNative

    public var title: String {
        switch self {
        case .localManaged: "Local"
        case .openAICompatible: "OpenAI-compatible / Self-hosted GPU"
        case .anthropic: "Anthropic"
        case .ollamaNative: "Ollama"
        }
    }
}

public enum LLMAuthMode: String, Codable, Sendable {
    case none, bearer, customHeader
}

/// Non-secret settings only. Header values live alongside the API key, not in this profile.
public struct LLMProviderProfile: Codable, Equatable, Sendable {
    public var kind: LLMProviderKind
    public var baseURL: String
    public var modelID: String
    public var contextSize: Int
    public var authMode: LLMAuthMode
    public var authHeader: String
    public var allowInsecureHTTP: Bool

    public init(kind: LLMProviderKind = .localManaged, baseURL: String = "", modelID: String = "",
                contextSize: Int = 16_384, authMode: LLMAuthMode = .none,
                authHeader: String = "X-API-Key", allowInsecureHTTP: Bool = false) {
        self.kind = kind
        self.baseURL = baseURL
        self.modelID = modelID
        self.contextSize = contextSize
        self.authMode = kind == .anthropic ? .customHeader : authMode
        self.authHeader = kind == .anthropic ? "x-api-key" : authHeader
        self.allowInsecureHTTP = allowInsecureHTTP
    }

    public var host: String { URLComponents(string: baseURL)?.host ?? "" }

    public var isRemote: Bool {
        kind != .localManaged && !LLMConfig.isLoopbackHost(host)
    }

    public var modeLabel: String { isRemote ? "Remote: \(host)" : "Local" }

    public var credentialAccount: String {
        [kind.rawValue, baseURL, authMode.rawValue, authHeader.lowercased()].joined(separator: "|")
    }

    public func validated(requireModel: Bool = true) throws -> Self {
        guard kind != .localManaged else { return Self() }
        var copy = self
        let raw = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.contains("\\"), var parts = URLComponents(string: raw),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty, !host.contains("%"),
              host.rangeOfCharacter(from: .controlCharacters) == nil,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              (1...65535).contains(parts.port ?? 443) else {
            throw LLMConfigError.invalidEndpointURL(baseURL)
        }
        if scheme == "http", !LLMConfig.isLoopbackHost(host), !allowInsecureHTTP {
            throw LLMConfigError.provider("Remote LLMs require HTTPS. Allow insecure HTTP only on a trusted network.")
        }
        parts.scheme = scheme
        while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        guard let url = parts.url, url.host != nil else { throw LLMConfigError.invalidEndpointURL(baseURL) }
        copy.baseURL = url.absoluteString
        copy.modelID = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requireModel || !copy.modelID.isEmpty else {
            throw LLMConfigError.provider("Select a model or enter its ID (--model).")
        }
        guard (2_048...2_000_000).contains(contextSize) else {
            throw LLMConfigError.provider("Context size must be between 2048 and 2000000 tokens.")
        }
        if kind == .anthropic {
            copy.authMode = .customHeader
            copy.authHeader = "x-api-key"
        }
        if copy.authMode == .customHeader { try Self.validateHeader(copy.authHeader) }
        return copy
    }

    static func validateHeader(_ name: String) throws {
        let reserved = ["host", "connection", "content-length", "content-type", "transfer-encoding",
                        "cookie", "proxy-authorization", "anthropic-version", "upgrade", "expect"]
        guard !name.isEmpty, name.utf8.allSatisfy({ byte in
            (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 45 || byte == 95
        }), !reserved.contains(name.lowercased()) else {
            throw LLMConfigError.provider("Invalid or reserved HTTP header name.")
        }
    }
}

/// Encoded only by the Keychain store. Never part of diagnostics or portable settings.
public struct LLMCredentials: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var apiKey: String
    public var extraHeaders: [String: String]
    public var description: String { "[redacted]" }
    public var debugDescription: String { description }

    public init(apiKey: String = "", extraHeaders: [String: String] = [:]) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.extraHeaders = extraHeaders
    }

    func validate(for profile: LLMProviderProfile) throws {
        if profile.authMode != .none, apiKey.isEmpty {
            throw LLMConfigError.provider("Missing API key. Save it in Settings or use --api-key-env.")
        }
        var reserved: Set<String> = ["authorization", "x-api-key", profile.authHeader.lowercased()]
        for name in extraHeaders.keys {
            try LLMProviderProfile.validateHeader(name)
            guard reserved.insert(name.lowercased()).inserted else {
                throw LLMConfigError.provider("Duplicate or reserved header. Use the authentication fields for API keys.")
            }
        }
        guard apiKey.rangeOfCharacter(from: .controlCharacters) == nil,
              extraHeaders.values.allSatisfy({ $0.rangeOfCharacter(from: .controlCharacters) == nil }) else {
            throw LLMConfigError.provider("HTTP credentials and headers must not contain control characters.")
        }
    }
}
