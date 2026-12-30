import Darwin
import Foundation

public enum LLMConfigError: Error, Sendable, Equatable, LocalizedError {
    case invalidEndpointURL(String)
    case nonLoopbackHost(String)
    case provider(String)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpointURL:
            return "Invalid LLM base URL. Use HTTP(S) without credentials, query, or fragment."
        case .provider(let reason):
            return reason
        case .nonLoopbackHost(let host):
            return "Refusing non-loopback LLM host '\(host)'. Use localhost/127.0.0.1/::1, "
                + "or pass --allow-remote-llm to opt in."
        }
    }
}

public struct LLMConfig: Sendable, Equatable {
    public let executable: URL
    public let preset: String
    public let host: String
    public let port: Int
    public private(set) var contextSize: Int
    public let gpuLayers: Int
    public let threads: Int
    public let modelPath: URL
    public private(set) var profile = LLMProviderProfile()
    private(set) var credentials = LLMCredentials()
    public var isManaged: Bool { profile.kind == .localManaged }
    public var summaryModel: String { isManaged ? modelPath.lastPathComponent : profile.modelID }

    public init(
        executable: URL,
        preset: String = "-Q4u",
        host: String = "127.0.0.1",
        port: Int = 8090,
        contextSize: Int = 16384,
        gpuLayers: Int = 32,
        threads: Int = 8,
        modelPath: URL
    ) {
        self.executable = executable
        self.preset = preset
        self.host = host
        self.port = port
        self.contextSize = contextSize
        self.profile.contextSize = contextSize
        self.gpuLayers = gpuLayers
        self.threads = threads
        self.modelPath = modelPath
    }

    public var baseURL: URL {
        if !isManaged { return URL(string: profile.baseURL)! }
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = port
        return components.url ?? URL(string: "http://127.0.0.1:8090")!
    }

    public static func isLoopbackHost(_ rawHost: String) -> Bool {
        var host = rawHost
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard host.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        if host.hasPrefix("["), host.hasSuffix("]"), host.count >= 2 {
            host = String(host.dropFirst().dropLast())
        }
        if host.hasSuffix(".") {
            host.removeLast()
        }
        if host == "localhost" || host == "::1" {
            return true
        }
        var addr4 = in_addr()
        if inet_pton(AF_INET, host, &addr4) == 1 {
            let ip = UInt32(bigEndian: addr4.s_addr)
            return (ip >> 24) == 127
        }
        var addr6 = in6_addr()
        if inet_pton(AF_INET6, host, &addr6) == 1 {
            return withUnsafeBytes(of: addr6) { bytes in
                guard bytes.count == 16 else { return false }
                let isIPv6Loopback = bytes.prefix(15).allSatisfy { $0 == 0 } && bytes[15] == 1
                if isIPv6Loopback { return true }
                let isV4Mapped = bytes.prefix(10).allSatisfy { $0 == 0 }
                    && bytes[10] == 0xFF && bytes[11] == 0xFF
                return isV4Mapped && bytes[12] == 127
            }
        }
        return false
    }

    public func overridingEndpoint(
        urlString: String, allowRemote: Bool = false
    ) throws -> LLMConfig {
        try configured(
            profile: LLMProviderProfile(kind: .openAICompatible, baseURL: urlString,
                                        modelID: "local", contextSize: contextSize),
            allowRemote: allowRemote
        )
    }

    public func configured(
        profile: LLMProviderProfile, credentials: LLMCredentials = LLMCredentials(),
        allowRemote: Bool = false, requireModel: Bool = true
    ) throws -> LLMConfig {
        let profile = try profile.validated(requireModel: requireModel)
        guard profile.kind != .localManaged else { return self }
        let url = URL(string: profile.baseURL)!
        let host = url.host!
        guard !profile.isRemote || allowRemote else { throw LLMConfigError.nonLoopbackHost(host) }
        try credentials.validate(for: profile)
        var config = LLMConfig(
            executable: executable, preset: preset, host: host,
            port: url.port ?? (url.scheme == "https" ? 443 : 80), contextSize: profile.contextSize,
            gpuLayers: gpuLayers, threads: threads, modelPath: modelPath
        )
        config.profile = profile
        config.credentials = credentials
        return config
    }

    public func withContextSize(_ newContextSize: Int) -> LLMConfig {
        var config = self
        config.contextSize = max(2_048, newContextSize)
        config.profile.contextSize = config.contextSize
        return config
    }

    private var apiRoot: URL {
        baseURL.lastPathComponent == "v1" ? baseURL : baseURL.appendingPathComponent("v1")
    }

    public var modelsURL: URL {
        if profile.kind == .ollamaNative {
            let root = baseURL.lastPathComponent == "v1" ? baseURL.deletingLastPathComponent() : baseURL
            return root.appendingPathComponent("api/tags")
        }
        return apiRoot.appendingPathComponent("models")
    }

    public var chatCompletionsURL: URL {
        apiRoot.appendingPathComponent(profile.kind == .anthropic ? "messages" : "chat/completions")
    }

    public var serverArguments: [String] {
        [
            "-s", preset,
            "-p", "\(port)",
            "-c", "\(contextSize)",
            "-g", "\(gpuLayers)",
            "-t", "\(threads)",
        ]
    }

    public var launchCommand: String {
        let binary = executable.path.contains(" ") ? "'\(executable.path)'" : executable.path
        return ([binary] + serverArguments).joined(separator: " ")
    }

    public static func live(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> LLMConfig {
        func value(_ key: String) -> String? {
            guard
                let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
                !raw.isEmpty
            else {
                return nil
            }
            return raw
        }

        func expanded(_ raw: String) -> URL {
            URL(fileURLWithPath: NSString(string: raw).expandingTildeInPath)
        }

        func positiveInt(_ raw: String?, default defaultValue: Int) -> Int {
            guard let raw, let parsed = Int(raw), parsed > 0 else { return defaultValue }
            return parsed
        }

        let defaultExecutable = homeDirectory.appendingPathComponent("bin/llm")
        let executable: URL
        if let raw = value("MEETSUM_LLM_BIN") {
            executable = expanded(raw)
        } else if FileManager.default.isExecutableFile(atPath: defaultExecutable.path) {
            executable = defaultExecutable
        } else if let located = ExecutableLocator.locate("llm", environment: environment) {
            executable = located
        } else {
            executable = defaultExecutable
        }

        let defaultModel = homeDirectory.appendingPathComponent(
            "models/Qwen3.5-4B-Uncensored-HauhauCS-Aggressive-Q6_K.gguf"
        )
        let modelPath = (value("MEETSUM_LLM_MODEL") ?? value("QWEN35_4B_UC_PATH"))
            .map(expanded) ?? defaultModel

        let rawPreset = value("MEETSUM_LLM_PRESET") ?? "-Q4u"
        let preset = rawPreset.hasPrefix("-") ? rawPreset : "-\(rawPreset)"

        let requestedHost = value("MEETSUM_LLM_HOST") ?? "127.0.0.1"
        let host: String
        if isLoopbackHost(requestedHost) {
            host = requestedHost
        } else {
            Log.error(
                .llm,
                "Managed LLM is loopback-only. Choose an external provider to use a remote host."
            )
            host = "127.0.0.1"
        }

        return LLMConfig(
            executable: executable,
            preset: preset,
            host: host,
            port: positiveInt(value("MEETSUM_LLM_PORT"), default: 8090),
            contextSize: positiveInt(value("MEETSUM_LLM_CONTEXT"), default: 16384),
            gpuLayers: positiveInt(value("MEETSUM_LLM_GPU_LAYERS"), default: 32),
            threads: positiveInt(value("MEETSUM_LLM_THREADS"), default: 8),
            modelPath: modelPath
        )
    }
}

public enum ExecutableLocator {
    public static func locate(
        _ name: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        guard let path = environment["PATH"] else { return nil }
        for component in path.split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(component), isDirectory: true)
                .appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }
}
