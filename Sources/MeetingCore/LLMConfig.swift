import Foundation

public struct LLMConfig: Sendable, Equatable {
    public let executable: URL
    public let preset: String
    public let host: String
    public let port: Int
    public let contextSize: Int
    public let gpuLayers: Int
    public let threads: Int
    public let modelPath: URL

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
        self.gpuLayers = gpuLayers
        self.threads = threads
        self.modelPath = modelPath
    }

    public var baseURL: URL {
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = port
        return components.url ?? URL(string: "http://127.0.0.1:8090")!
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

        return LLMConfig(
            executable: executable,
            preset: preset,
            host: value("MEETSUM_LLM_HOST") ?? "127.0.0.1",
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
