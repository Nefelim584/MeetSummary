import Foundation
import MeetingCore
import Testing

@Suite("Paths and config")
struct PathsAndConfigTests {
    private var home: URL {
        URL(fileURLWithPath: "/Users/tester", isDirectory: true)
    }

    @Test func defaultPathsLiveUnderHome() {
        let paths = Paths.resolve(environment: [:], homeDirectory: home)
        #expect(paths.appSupport == home.appendingPathComponent(
            "Library/Application Support/MeetSummary",
            isDirectory: true
        ))
        #expect(paths.recordings == paths.appSupport.appendingPathComponent("Recordings", isDirectory: true))
        #expect(paths.models == paths.appSupport.appendingPathComponent("Models", isDirectory: true))
        #expect(paths.logs == home.appendingPathComponent("Library/Logs/MeetSummary", isDirectory: true))
        #expect(paths.vault == home.appendingPathComponent("Documents/Obsidian Vault", isDirectory: true))
    }

    @Test func appSupportOverrideMovesDependentDirectories() {
        let base = URL(fileURLWithPath: "/tmp/meetsummary-test/app-support", isDirectory: true)
        let paths = Paths.resolve(
            environment: ["MEETSUM_APP_SUPPORT": base.path],
            homeDirectory: home
        )
        #expect(paths.appSupport == base)
        #expect(paths.recordings == base.appendingPathComponent("Recordings", isDirectory: true))
        #expect(paths.models == base.appendingPathComponent("Models", isDirectory: true))
        #expect(paths.logs == home.appendingPathComponent("Library/Logs/MeetSummary", isDirectory: true))
        #expect(paths.vault == home.appendingPathComponent("Documents/Obsidian Vault", isDirectory: true))
    }

    @Test func individualOverridesWin() {
        let recordings = URL(fileURLWithPath: "/tmp/meetsummary-test/recordings", isDirectory: true)
        let models = URL(fileURLWithPath: "/tmp/meetsummary-test/models", isDirectory: true)
        let logs = URL(fileURLWithPath: "/tmp/meetsummary-test/logs", isDirectory: true)
        let vault = URL(fileURLWithPath: "/tmp/meetsummary-test/vault", isDirectory: true)

        let paths = Paths.resolve(
            environment: [
                "MEETSUM_RECORDINGS_DIR": recordings.path,
                "MEETSUM_MODELS_DIR": models.path,
                "MEETSUM_LOGS_DIR": logs.path,
                "MEETSUM_VAULT_DIR": vault.path,
            ],
            homeDirectory: home
        )
        #expect(paths.recordings == recordings)
        #expect(paths.models == models)
        #expect(paths.logs == logs)
        #expect(paths.vault == vault)
    }

    @Test func blankOverridesAreIgnored() {
        let paths = Paths.resolve(
            environment: [
                "MEETSUM_APP_SUPPORT": "   ",
                "MEETSUM_RECORDINGS_DIR": "",
                "MEETSUM_VAULT_DIR": "\n",
            ],
            homeDirectory: home
        )
        #expect(paths.appSupport == home.appendingPathComponent(
            "Library/Application Support/MeetSummary",
            isDirectory: true
        ))
        #expect(paths.recordings == paths.appSupport.appendingPathComponent("Recordings", isDirectory: true))
        #expect(paths.vault == home.appendingPathComponent("Documents/Obsidian Vault", isDirectory: true))
    }

    @Test func llmConfigReadsOverrides() {
        let config = LLMConfig.live(
            environment: [
                "MEETSUM_LLM_BIN": "/tmp/meetsummary-test/bin/llm",
                "MEETSUM_LLM_PRESET": "Q4u",
                "MEETSUM_LLM_HOST": "127.0.0.2",
                "MEETSUM_LLM_PORT": "9123",
                "MEETSUM_LLM_CONTEXT": "2048",
                "MEETSUM_LLM_GPU_LAYERS": "10",
                "MEETSUM_LLM_THREADS": "4",
                "MEETSUM_LLM_MODEL": "/tmp/meetsummary-test/models/model.gguf",
                "PATH": "/nonexistent",
            ],
            homeDirectory: home
        )

        #expect(config.executable == URL(fileURLWithPath: "/tmp/meetsummary-test/bin/llm"))
        #expect(config.preset == "-Q4u")
        #expect(config.host == "127.0.0.2")
        #expect(config.port == 9123)
        #expect(config.contextSize == 2048)
        #expect(config.gpuLayers == 10)
        #expect(config.threads == 4)
        #expect(config.modelPath == URL(fileURLWithPath: "/tmp/meetsummary-test/models/model.gguf"))
        #expect(config.serverArguments == [
            "-s", "-Q4u", "-p", "9123", "-c", "2048", "-g", "10", "-t", "4",
        ])
        #expect(config.modelsURL.absoluteString == "http://127.0.0.2:9123/v1/models")
        #expect(config.chatCompletionsURL.absoluteString == "http://127.0.0.2:9123/v1/chat/completions")
        #expect(config.launchCommand == "/tmp/meetsummary-test/bin/llm -s -Q4u -p 9123 -c 2048 -g 10 -t 4")
    }

    @Test func llmConfigDefaultsAndInvalidNumbersFallBack() {
        let config = LLMConfig.live(
            environment: [
                "PATH": "/nonexistent",
                "MEETSUM_LLM_PORT": "nope",
                "MEETSUM_LLM_CONTEXT": "-1",
                "MEETSUM_LLM_GPU_LAYERS": "0",
                "MEETSUM_LLM_THREADS": "x",
            ],
            homeDirectory: home
        )

        #expect(config.executable == home.appendingPathComponent("bin/llm"))
        #expect(config.preset == "-Q4u")
        #expect(config.host == "127.0.0.1")
        #expect(config.port == 8090)
        #expect(config.contextSize == 16384)
        #expect(config.gpuLayers == 32)
        #expect(config.threads == 8)
        #expect(config.modelPath == home.appendingPathComponent(
            "models/Qwen3.5-4B-Uncensored-HauhauCS-Aggressive-Q6_K.gguf"
        ))
    }

    @Test func executableLocatorSearchesPath() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryLocator-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let tool = directory.appendingPathComponent("llm")
        try Data().write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)

        #expect(ExecutableLocator.locate("llm", environment: ["PATH": directory.path]) == tool)
    }

    @Test func appConfigCombinesPathsAndLLM() {
        let appSupport = URL(fileURLWithPath: "/tmp/meetsummary-test/app", isDirectory: true)
        let config = AppConfig.live(
            environment: [
                "MEETSUM_APP_SUPPORT": appSupport.path,
                "MEETSUM_LLM_PORT": "9123",
                "PATH": "/nonexistent",
            ],
            homeDirectory: home
        )
        #expect(config.paths.appSupport == appSupport)
        #expect(config.llm.port == 9123)
    }

    @Test func llmConfigEnforcesLoopbackHostByDefault() {
        #expect(LLMConfig.isLoopbackHost("127.0.0.1"))
        #expect(LLMConfig.isLoopbackHost("127.0.0.2"))
        #expect(LLMConfig.isLoopbackHost("localhost"))
        #expect(LLMConfig.isLoopbackHost("LOCALHOST"))
        #expect(LLMConfig.isLoopbackHost("::1"))
        #expect(LLMConfig.isLoopbackHost("[::1]"))
        #expect(!LLMConfig.isLoopbackHost("192.168.1.50"))
        #expect(!LLMConfig.isLoopbackHost("api.example.com"))
        #expect(!LLMConfig.isLoopbackHost("127.0.0.1.evil.com"))
        #expect(!LLMConfig.isLoopbackHost("0.0.0.0"))

        let rejected = LLMConfig.live(
            environment: [
                "MEETSUM_LLM_HOST": "192.168.1.50",
                "PATH": "/nonexistent",
            ],
            homeDirectory: home
        )
        #expect(rejected.host == "127.0.0.1")

        let legacyOverride = LLMConfig.live(
            environment: [
                "MEETSUM_LLM_HOST": "192.168.1.50",
                "MEETSUM_LLM_ALLOW_REMOTE": "1",
                "PATH": "/nonexistent",
            ],
            homeDirectory: home
        )
        #expect(legacyOverride.host == "127.0.0.1")
    }

    @Test func remoteOptInAndPlaintextOptInAreIndependent() throws {
        let base = LLMConfig.live(environment: [:], homeDirectory: home)
        var profile = LLMProviderProfile(
            kind: .openAICompatible, baseURL: "http://192.168.1.50:8000", modelID: "gpu"
        )
        #expect(throws: LLMConfigError.self) {
            try base.configured(profile: profile, allowRemote: true)
        }
        profile.allowInsecureHTTP = true
        #expect(throws: LLMConfigError.nonLoopbackHost("192.168.1.50")) {
            try base.configured(profile: profile)
        }
        let allowed = try base.configured(profile: profile, allowRemote: true)
        #expect(allowed.chatCompletionsURL.absoluteString == "http://192.168.1.50:8000/v1/chat/completions")
        #expect(allowed.profile.modeLabel == "Remote: 192.168.1.50")
        profile.baseURL = "http://localhost:8000"
        profile.allowInsecureHTTP = false
        let loopback = try base.configured(profile: profile)
        #expect(!loopback.profile.isRemote)
        #expect(!loopback.isManaged)
    }

    @Test(arguments: [
        "https://user:secret@example.com", "https://example.com/v1?key=secret",
        "https://example.com/#secret", "http://127.0.0.1.evil.example", "http://localhost%00.example",
    ])
    func invalidOrInsecureEndpointsAreRejectedBeforeDiscovery(_ url: String) {
        let profile = LLMProviderProfile(kind: .openAICompatible, baseURL: url)
        #expect(throws: LLMConfigError.self) { try profile.validated(requireModel: false) }
    }

    @Test func rejectsMissingKeysAndUnsafeHeaderOverrides() {
        let base = LLMConfig.live(environment: [:], homeDirectory: home)
        let profile = LLMProviderProfile(
            kind: .anthropic, baseURL: "https://api.anthropic.com", modelID: "test"
        )
        for credentials in [
            LLMCredentials(), LLMCredentials(apiKey: "key\r\nHost: invalid"),
            LLMCredentials(apiKey: "key", extraHeaders: ["Host": "invalid"]),
            LLMCredentials(apiKey: "key", extraHeaders: ["X-API-Key": "overridden"]),
        ] {
            #expect(throws: LLMConfigError.self) {
                try base.configured(profile: profile, credentials: credentials, allowRemote: true)
            }
        }
    }

    @Test func llmConfigOverridingEndpointPreservesSchemePathAndDefaultPort() throws {
        let base = LLMConfig.live(environment: ["PATH": "/nonexistent"], homeDirectory: home)

        let httpsProxy = try base.overridingEndpoint(urlString: "https://localhost/api/llm/")
        #expect(httpsProxy.baseURL.absoluteString == "https://localhost/api/llm")
        #expect(httpsProxy.modelsURL.absoluteString == "https://localhost/api/llm/v1/models")
        #expect(httpsProxy.chatCompletionsURL.absoluteString == "https://localhost/api/llm/v1/chat/completions")
        #expect(httpsProxy.port == 443)

        let ipv6 = try base.overridingEndpoint(urlString: "http://[::1]:9001/local")
        #expect(ipv6.modelsURL.absoluteString == "http://[::1]:9001/local/v1/models")
        #expect(ipv6.chatCompletionsURL.absoluteString == "http://[::1]:9001/local/v1/chat/completions")
        #expect(ipv6.port == 9001)

        #expect(throws: LLMConfigError.nonLoopbackHost("llm.example.com")) {
            _ = try base.overridingEndpoint(urlString: "https://llm.example.com/openai")
        }

        let optedInRemote = try base.overridingEndpoint(
            urlString: "https://llm.example.com/openai",
            allowRemote: true
        )
        #expect(optedInRemote.modelsURL.absoluteString == "https://llm.example.com/openai/v1/models")

        #expect(throws: LLMConfigError.invalidEndpointURL("ftp://127.0.0.1:8090")) {
            _ = try base.overridingEndpoint(urlString: "ftp://127.0.0.1:8090")
        }
    }
}
