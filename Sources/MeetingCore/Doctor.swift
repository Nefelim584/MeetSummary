import Foundation

public enum CheckStatus: String, Codable, Sendable, CaseIterable {
    case pass
    case warn
    case fail
    case skipped

    public var symbol: String {
        switch self {
        case .pass: return "✓"
        case .warn: return "!"
        case .fail: return "✗"
        case .skipped: return "-"
        }
    }
}

public struct DoctorCheck: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let status: CheckStatus
    public let detail: String
    public let remediation: String?

    public init(
        id: String,
        title: String,
        status: CheckStatus,
        detail: String,
        remediation: String? = nil
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.detail = detail
        self.remediation = remediation
    }
}

public struct DoctorSummary: Codable, Sendable, Equatable {
    public let passed: Int
    public let warnings: Int
    public let failed: Int
    public let skipped: Int

    public init(checks: [DoctorCheck]) {
        passed = checks.filter { $0.status == .pass }.count
        warnings = checks.filter { $0.status == .warn }.count
        failed = checks.filter { $0.status == .fail }.count
        skipped = checks.filter { $0.status == .skipped }.count
    }
}

public struct DoctorReport: Codable, Sendable, Equatable {
    public let app: String
    public let version: String
    public let generatedAt: Date
    public let platform: String
    public let checks: [DoctorCheck]
    public let summary: DoctorSummary

    public var healthy: Bool {
        summary.failed == 0
    }

    public init(
        app: String = AppInfo.name,
        version: String = AppInfo.version,
        generatedAt: Date = Date(),
        platform: String,
        checks: [DoctorCheck],
        summary: DoctorSummary
    ) {
        self.app = app
        self.version = version
        self.generatedAt = generatedAt
        self.platform = platform
        self.checks = checks
        self.summary = summary
    }

    public func humanReadable() -> String {
        var lines = ["\(app) \(version) — doctor", platform, ""]
        for check in checks {
            lines.append("\(check.status.symbol) \(check.title) — \(check.detail)")
            if let remediation = check.remediation {
                lines.append("    → \(remediation)")
            }
        }
        lines.append("")
        lines.append(
            "Summary: \(summary.passed) passed, \(summary.warnings) warnings, "
                + "\(summary.failed) failed, \(summary.skipped) skipped"
        )
        lines.append(healthy ? "Result: OK" : "Result: action required")
        return lines.joined(separator: "\n")
    }
}

public struct DoctorContext: Sendable {
    public typealias ProcessCheck = @Sendable (
        URL,
        [String],
        [String: String]?,
        TimeInterval
    ) async -> ProcessResult

    public let paths: Paths
    public let llmConfig: LLMConfig
    public let systemInfo: SystemInfo
    public let microphone: MicrophoneAuthorization
    public let systemAudio: SystemAudioAuthorization
    public let runProcess: ProcessCheck
    public let checkLLMHealth: @Sendable () async -> LLMHealth

    public init(
        paths: Paths,
        llmConfig: LLMConfig,
        systemInfo: SystemInfo,
        microphone: MicrophoneAuthorization,
        systemAudio: SystemAudioAuthorization = .authorized,
        runProcess: @escaping ProcessCheck,
        checkLLMHealth: @escaping @Sendable () async -> LLMHealth
    ) {
        self.paths = paths
        self.llmConfig = llmConfig
        self.systemInfo = systemInfo
        self.microphone = microphone
        self.systemAudio = systemAudio
        self.runProcess = runProcess
        self.checkLLMHealth = checkLLMHealth
    }

    public static func live(appConfig: AppConfig) -> DoctorContext {
        let runner = ProcessRunner()
        let config = appConfig.llm
        return DoctorContext(
            paths: appConfig.paths,
            llmConfig: config,
            systemInfo: SystemInfo.current(),
            microphone: MicrophonePermission.current(),
            systemAudio: SystemAudioPermission.current(),
            runProcess: { executable, arguments, environment, timeout in
                await runner.run(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    timeout: timeout
                )
            },
            checkLLMHealth: {
                await LLMClient(config: config).health(timeout: config.isManaged ? 2 : 12)
            }
        )
    }
}

public struct Doctor: Sendable {
    public let context: DoctorContext

    public init(context: DoctorContext) {
        self.context = context
    }

    public func run(startLLMServer: Bool = false) async -> DoctorReport {
        var checks: [DoctorCheck] = []
        checks.append(checkOperatingSystem())
        checks.append(checkArchitecture())
        checks.append(checkMemory())
        checks.append(checkDisk())
        checks.append(await checkXcode())
        checks.append(checkMicrophone())
        checks.append(checkSystemAudio())
        if context.llmConfig.isManaged { checks.append(await checkLLMBinary()) }
        checks.append(checkModels())
        checks.append(await checkLLMEndpoint(startIfNeeded: startLLMServer))
        checks.append(checkDirectory(
            id: "paths.recordings",
            title: "Recordings directory",
            url: context.paths.recordings
        ))
        checks.append(checkDirectory(
            id: "paths.logs",
            title: "Logs directory",
            url: context.paths.logs
        ))
        checks.append(checkStore())
        checks.append(checkVault())

        return DoctorReport(
            platform: platformDescription(),
            checks: checks,
            summary: DoctorSummary(checks: checks)
        )
    }

    private func platformDescription() -> String {
        let info = context.systemInfo
        var text = "macOS \(info.osVersion) (\(info.architecture)), "
            + "\(Format.gibibytes(info.physicalMemoryBytes)) RAM"
        if let free = info.freeDiskBytes {
            text += ", \(Format.bytes(free)) free"
        }
        return text
    }

    private func checkOperatingSystem() -> DoctorCheck {
        let current = context.systemInfo.osVersion
        let required = AppInfo.minimumMacOS
        let status: CheckStatus = current >= required ? .pass : .fail
        return DoctorCheck(
            id: "os.version",
            title: "macOS version",
            status: status,
            detail: "\(current) (requires \(required)+)",
            remediation: status == .fail ? "Update macOS to \(required) or newer." : nil
        )
    }

    private func checkArchitecture() -> DoctorCheck {
        let architecture = context.systemInfo.architecture
        if architecture == "arm64" {
            return DoctorCheck(
                id: "cpu.architecture",
                title: "CPU architecture",
                status: .pass,
                detail: "Apple Silicon (arm64)"
            )
        }
        return DoctorCheck(
            id: "cpu.architecture",
            title: "CPU architecture",
            status: .warn,
            detail: "\(architecture) (Apple Silicon is the supported target)",
            remediation: "Use an Apple Silicon Mac for on-device ASR and diarization."
        )
    }

    private func checkMemory() -> DoctorCheck {
        let bytes = context.systemInfo.physicalMemoryBytes
        let status: CheckStatus
        let remediation: String?
        if bytes >= UInt64(16) * 1_073_741_824 {
            status = .pass
            remediation = nil
        } else if bytes >= UInt64(8) * 1_073_741_824 {
            status = .warn
            remediation = "16 GB is the supported minimum for sequential ASR, diarization, and LLM."
        } else {
            status = .fail
            remediation = "At least 8 GB is required; 16 GB is recommended."
        }
        return DoctorCheck(
            id: "memory",
            title: "Memory",
            status: status,
            detail: Format.gibibytes(bytes),
            remediation: remediation
        )
    }

    private func checkDisk() -> DoctorCheck {
        guard let free = context.systemInfo.freeDiskBytes else {
            return DoctorCheck(
                id: "disk.free",
                title: "Free disk",
                status: .skipped,
                detail: "could not read free space"
            )
        }
        let gib: Int64 = 1_073_741_824
        let status: CheckStatus
        let remediation: String?
        if free >= Int64(10) * gib {
            status = .pass
            remediation = nil
        } else if free >= Int64(2) * gib {
            status = .warn
            remediation = "10 GB free is recommended for models and recordings."
        } else {
            status = .fail
            remediation = "Free at least 10 GB before recording or downloading models."
        }
        return DoctorCheck(
            id: "disk.free",
            title: "Free disk",
            status: status,
            detail: Format.bytes(free),
            remediation: remediation
        )
    }

    private func checkXcode() async -> DoctorCheck {
        let xcodeApp = context.systemInfo.xcodeAppURL
        let selectResult = await context.runProcess(
            URL(fileURLWithPath: "/usr/bin/xcode-select"),
            ["-p"],
            nil,
            5
        )
        let selected = selectResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedIsXcode = selectResult.succeeded
            && selected.contains(".app/Contents/Developer")
            && FileManager.default.fileExists(atPath: selected)

        if selectedIsXcode {
            let xcodebuild = URL(fileURLWithPath: "/usr/bin/xcodebuild")
            guard FileManager.default.isExecutableFile(atPath: xcodebuild.path) else {
                return DoctorCheck(
                    id: "xcode",
                    title: "Xcode",
                    status: .warn,
                    detail: "xcode-select points to \(selected), but xcodebuild is missing",
                    remediation: "Reinstall Xcode from the App Store."
                )
            }
            let build = await context.runProcess(xcodebuild, ["-version"], nil, 20)
            if build.succeeded {
                let version = abbreviated(build.combinedOutput.replacingOccurrences(of: "\n", with: " / "))
                return DoctorCheck(
                    id: "xcode",
                    title: "Xcode",
                    status: .pass,
                    detail: version
                )
            }
            return DoctorCheck(
                id: "xcode",
                title: "Xcode",
                status: .warn,
                detail: "xcode-select points to \(selected), but xcodebuild failed: "
                    + abbreviated(build.combinedOutput),
                remediation: "Verify the installation with xcodebuild -version."
            )
        }

        if let xcodeApp {
            return DoctorCheck(
                id: "xcode",
                title: "Xcode",
                status: .warn,
                detail: "Xcode.app found at \(xcodeApp.path), but xcode-select points to "
                    + (selected.isEmpty ? "an unknown location" : selected),
                remediation: sudoSelectCommand(for: xcodeApp)
            )
        }

        return DoctorCheck(
            id: "xcode",
            title: "Xcode",
            status: .skipped,
            detail: "Xcode.app not installed (only required to build from source)"
        )
    }

    private func sudoSelectCommand(for xcodeApp: URL) -> String {
        "sudo xcode-select -s \(xcodeApp.path)/Contents/Developer"
    }

    private func checkMicrophone() -> DoctorCheck {
        switch context.microphone {
        case .authorized:
            return DoctorCheck(
                id: "microphone",
                title: "Microphone permission",
                status: .pass,
                detail: "authorized for this process"
            )
        case .notDetermined:
            return DoctorCheck(
                id: "microphone",
                title: "Microphone permission",
                status: .warn,
                detail: "not requested yet; the app will prompt on first recording",
                remediation: "Accept the prompt, or enable it in System Settings → Privacy & Security → Microphone."
            )
        case .denied:
            return DoctorCheck(
                id: "microphone",
                title: "Microphone permission",
                status: .fail,
                detail: "denied for this process",
                remediation: "System Settings → Privacy & Security → Microphone → enable MeetSummary (or the terminal running `meet`)."
            )
        case .restricted:
            return DoctorCheck(
                id: "microphone",
                title: "Microphone permission",
                status: .fail,
                detail: "restricted by system policy",
                remediation: "Check Screen Time / MDM microphone restrictions."
            )
        case .unknown:
            return DoctorCheck(
                id: "microphone",
                title: "Microphone permission",
                status: .warn,
                detail: "authorization status is unknown"
            )
        }
    }

    private func checkSystemAudio() -> DoctorCheck {
        switch context.systemAudio {
        case .authorized:
            return DoctorCheck(
                id: "system.audio",
                title: "System audio permission",
                status: .pass,
                detail: "authorized for this process"
            )
        case .notDetermined:
            return DoctorCheck(
                id: "system.audio",
                title: "System audio permission",
                status: .warn,
                detail: "not requested yet; macOS will prompt on first recording",
                remediation: "Accept the prompt, or enable MeetSummary in System Settings → Privacy & Security → Screen & System Audio Recording."
            )
        case .unavailable:
            return DoctorCheck(
                id: "system.audio",
                title: "System audio permission",
                status: .warn,
                detail: "cannot preflight on this macOS build; macOS will prompt on first recording",
                remediation: "Verify MeetSummary is enabled in System Settings → Privacy & Security → Screen & System Audio Recording."
            )
        case .denied:
            return DoctorCheck(
                id: "system.audio",
                title: "System audio permission",
                status: .fail,
                detail: "denied for this process",
                remediation: "System Settings → Privacy & Security → Screen & System Audio Recording → enable MeetSummary."
            )
        }
    }

    private func checkLLMBinary() async -> DoctorCheck {
        let executable = context.llmConfig.executable
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            return DoctorCheck(
                id: "llm.binary",
                title: "llm launcher",
                status: .fail,
                detail: "not executable at \(executable.path)",
                remediation: "Install the llm wrapper at ~/bin/llm or set MEETSUM_LLM_BIN."
            )
        }

        let result = await context.runProcess(executable, ["-h"], nil, 5)
        if result.timedOut {
            return DoctorCheck(
                id: "llm.binary",
                title: "llm launcher",
                status: .fail,
                detail: "\(executable.path) -h timed out",
                remediation: "Check the wrapper script manually."
            )
        }
        guard result.succeeded else {
            return DoctorCheck(
                id: "llm.binary",
                title: "llm launcher",
                status: .fail,
                detail: "\(executable.path) -h failed: \(abbreviated(result.combinedOutput))",
                remediation: "Run `\(executable.path) -h` in a terminal and fix the reported error."
            )
        }

        let usage = result.combinedOutput
        let preset = context.llmConfig.preset.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasServerMode = usage.contains("-s")
        let hasPreset = preset.isEmpty || usage.contains(preset)
        if hasServerMode && hasPreset {
            let presetNote = preset.isEmpty ? "server mode" : "server mode and \(preset) preset"
            return DoctorCheck(
                id: "llm.binary",
                title: "llm launcher",
                status: .pass,
                detail: "\(executable.path) reports \(presetNote)"
            )
        }
        let expected = preset.isEmpty ? "-s" : "-s or \(preset)"
        return DoctorCheck(
            id: "llm.binary",
            title: "llm launcher",
            status: .warn,
            detail: "help output is missing expected flags (\(expected))",
            remediation: "Verify the wrapper version and preset."
        )
    }

    private func checkModels() -> DoctorCheck {
        let modelsDirectory = context.paths.models
        if let error = probeWritableDirectory(modelsDirectory) {
            return DoctorCheck(
                id: "models",
                title: "Model directory",
                status: .fail,
                detail: "\(modelsDirectory.path) is not writable: \(error)",
                remediation: "Fix permissions or set MEETSUM_MODELS_DIR."
            )
        }

        let model = context.llmConfig.isManaged ? context.llmConfig.modelPath : nil
        let health = ModelHealth.check(paths: context.paths, llmModelPath: model)
        if health.isReadyForProcessing && (model == nil || health.llm) {
            return DoctorCheck(
                id: "models",
                title: "Model directory",
                status: .pass,
                detail: "\(modelsDirectory.path) writable; Parakeet, pyannote and Silero VAD present. "
                    + (model == nil ? "No local GGUF required." : "Local LLM present.")
            )
        }

        return DoctorCheck(
            id: "models",
            title: "Model directory",
            status: .fail,
            detail: "Missing: " + (health.missing.joined(separator: "; ")),
            remediation: "Open onboarding and download the missing models."
                + (model == nil ? "" : " Set MEETSUM_LLM_MODEL for the GGUF if needed.")
        )
    }

    private func checkLLMEndpoint(startIfNeeded: Bool) async -> DoctorCheck {
        let config = context.llmConfig
        let endpoint = config.modelsURL.absoluteString
        if !config.isManaged {
            let health = await context.checkLLMHealth()
            return DoctorCheck(
                id: "llm.endpoint", title: config.profile.kind.title,
                status: health.isUp ? .pass : .warn,
                detail: "\(config.profile.modeLabel) · \(config.summaryModel) · "
                    + (health.reason ?? "Retrieved \(health.models.count) models"),
                remediation: health.isUp ? nil : "Check the provider URL, credentials and model-list access."
            )
        }
        let controller = LLMServerController()
        let sessionManager = LLMSessionManager(
            checkHealth: { _ in await self.context.checkLLMHealth() },
            startServer: { cfg, logs in try controller.start(config: cfg, logsDirectory: logs) },
            waitForHealth: { cfg, timeout in await controller.waitForHealth(config: cfg, timeout: timeout) },
            stopServer: { await controller.stopAsync() }
        )

        do {
            return try await sessionManager.withSession(
                config: config,
                logsDirectory: context.paths.logs,
                autoStart: startIfNeeded,
                startupTimeout: 90
            ) { session in
                switch session.health {
                case .up(let models):
                    let suffix = session.startedTemporarily
                        ? " (temporary server started and stopped by doctor)"
                        : ""
                    let modelText = models.isEmpty
                        ? "no model ids reported"
                        : models.joined(separator: ", ")
                    return DoctorCheck(
                        id: "llm.endpoint",
                        title: "LLM server",
                        status: .pass,
                        detail: "reachable at \(endpoint); models: \(modelText)\(suffix)"
                    )
                case .down(let reason):
                    return DoctorCheck(
                        id: "llm.endpoint",
                        title: "LLM server",
                        status: .warn,
                        detail: "not reachable at \(endpoint): \(reason)",
                        remediation: "Start it with: \(config.launchCommand)"
                    )
                }
            }
        } catch {
            return DoctorCheck(
                id: "llm.endpoint",
                title: "LLM server",
                status: .warn,
                detail: "not reachable at \(endpoint); start failed: \(error.localizedDescription)",
                remediation: "Start it manually: \(config.launchCommand)"
            )
        }
    }

    private func checkDirectory(id: String, title: String, url: URL) -> DoctorCheck {
        if let error = probeWritableDirectory(url) {
            return DoctorCheck(
                id: id,
                title: title,
                status: .fail,
                detail: "\(url.path) is not writable: \(error)",
                remediation: "Fix permissions or choose another directory with an environment override."
            )
        }
        return DoctorCheck(
            id: id,
            title: title,
            status: .pass,
            detail: "writable at \(url.path)"
        )
    }

    private func checkStore() -> DoctorCheck {
        let appSupport = context.paths.appSupport
        if let error = probeWritableDirectory(appSupport) {
            return DoctorCheck(
                id: "library.store",
                title: "Meeting library",
                status: .fail,
                detail: "\(appSupport.path) is not writable: \(error)",
                remediation: "Fix permissions or set MEETSUM_APP_SUPPORT."
            )
        }
        return DoctorCheck(
            id: "library.store",
            title: "Meeting library",
            status: .pass,
            detail: "writable; database at \(context.paths.libraryDatabase.path)"
        )
    }

    private func checkVault() -> DoctorCheck {
        let vault = context.paths.vault
        if let error = probeWritableDirectory(vault) {
            return DoctorCheck(
                id: "vault",
                title: "Obsidian vault",
                status: .fail,
                detail: "\(vault.path) is not writable: \(error)",
                remediation: "Create the vault or set MEETSUM_VAULT_DIR."
            )
        }

        let obsidianDirectory = vault.appendingPathComponent(".obsidian", isDirectory: true)
        if FileManager.default.fileExists(atPath: obsidianDirectory.path) {
            return DoctorCheck(
                id: "vault",
                title: "Obsidian vault",
                status: .pass,
                detail: "Obsidian vault detected at \(vault.path)"
            )
        }
        return DoctorCheck(
            id: "vault",
            title: "Obsidian vault",
            status: .warn,
            detail: "\(vault.path) is writable but has no .obsidian folder",
            remediation: "Point MEETSUM_VAULT_DIR at a real Obsidian vault."
        )
    }

    private func probeWritableDirectory(_ url: URL) -> String? {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
            let probe = url.appendingPathComponent(".meetsummary-write-test-\(UUID().uuidString)")
            try Data("probe".utf8).write(to: probe, options: .atomic)
            try fileManager.removeItem(at: probe)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func abbreviated(_ value: String, limit: Int = 240) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstLine = trimmed.split(whereSeparator: { $0.isNewline }).first.map(String.init) ?? trimmed
        guard firstLine.count > limit else { return firstLine }
        return String(firstLine.prefix(limit)) + "…"
    }
}
