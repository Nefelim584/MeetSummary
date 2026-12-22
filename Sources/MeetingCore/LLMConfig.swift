import Darwin
import Foundation

public enum LLMConfigError: Error, Sendable, Equatable, LocalizedError {
    case invalidEndpointURL(String)
    case nonLoopbackHost(String)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpointURL(let raw):
            return "Invalid LLM URL '\(raw)': must be an http:// or https:// URL with a host."
        case .nonLoopbackHost(let host):
            return "Refusing non-loopback LLM host '\(host)'. Use localhost/127.0.0.1/::1, "
                + "or pass --allow-remote-llm (or set MEETSUM_LLM_ALLOW_REMOTE=1) to opt in."
        }
    }
}

public struct LLMConfig: Sendable, Equatable {
    public let executable: URL
    public let preset: String
    public let host: String
    public let port: Int
    public let contextSize: Int
    public let gpuLayers: Int
    public let threads: Int
    public let modelPath: URL
    public let endpointURL: URL?

    public init(
        executable: URL,
        preset: String = "-Q4u",
        host: String = "127.0.0.1",
        port: Int = 8090,
        contextSize: Int = 16384,
        gpuLayers: Int = 32,
        threads: Int = 8,
        modelPath: URL,
        endpointURL: URL? = nil
    ) {
        self.executable = executable
        self.preset = preset
        self.host = host
        self.port = port
        self.contextSize = contextSize
        self.gpuLayers = gpuLayers
        self.threads = threads
        self.modelPath = modelPath
        self.endpointURL = endpointURL
    }

    public var baseURL: URL {
        if let endpointURL {
            return endpointURL
        }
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

    public static func allowsRemoteEnvironment(
        _ environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard let raw = environment["MEETSUM_LLM_ALLOW_REMOTE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        else {
            return false
        }
        return raw == "1" || raw == "true" || raw == "yes"
    }

    public func overridingEndpoint(
        urlString: String,
        allowRemote: Bool = false
    ) throws -> LLMConfig {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            let components = URLComponents(string: trimmed),
            let scheme = components.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let rawHost = components.host,
            !rawHost.isEmpty
        else {
            throw LLMConfigError.invalidEndpointURL(urlString)
        }

        if !allowRemote && !Self.isLoopbackHost(rawHost) {
            throw LLMConfigError.nonLoopbackHost(rawHost)
        }

        var normalized = URLComponents()
        normalized.scheme = scheme
        normalized.host = rawHost
        normalized.port = components.port
        var path = components.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        normalized.path = path == "/" ? "" : path

        guard let resolvedBaseURL = normalized.url else {
            throw LLMConfigError.invalidEndpointURL(urlString)
        }

        let effectivePort = components.port ?? (scheme == "https" ? 443 : 80)
        return LLMConfig(
            executable: executable,
            preset: preset,
            host: rawHost,
            port: effectivePort,
            contextSize: contextSize,
            gpuLayers: gpuLayers,
            threads: threads,
            modelPath: modelPath,
            endpointURL: resolvedBaseURL
        )
    }

    public func withContextSize(_ newContextSize: Int) -> LLMConfig {
        LLMConfig(
            executable: executable,
            preset: preset,
            host: host,
            port: port,
            contextSize: max(2_048, newContextSize),
            gpuLayers: gpuLayers,
            threads: threads,
            modelPath: modelPath,
            endpointURL: endpointURL
        )
    }

    public var modelsURL: URL {
        baseURL.appendingPathComponent("v1/models")
    }

    public var chatCompletionsURL: URL {
        baseURL.appendingPathComponent("v1/chat/completions")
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
        if isLoopbackHost(requestedHost) || allowsRemoteEnvironment(environment) {
            host = requestedHost
        } else {
            Log.error(
                .llm,
                "ignoring non-loopback MEETSUM_LLM_HOST '\(requestedHost)' without "
                    + "MEETSUM_LLM_ALLOW_REMOTE=1; falling back to 127.0.0.1"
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
