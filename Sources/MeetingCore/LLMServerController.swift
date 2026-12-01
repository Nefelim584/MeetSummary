import Darwin
import Foundation

public enum LLMServerError: Error, Sendable, LocalizedError {
    case launcherMissing(URL)
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .launcherMissing(let url):
            return "llm launcher not found or not executable at \(url.path)"
        case .launchFailed(let message):
            return "could not start llm: \(message)"
        }
    }
}

/// Owns one `llm -s` child process. Starting is synchronous; health-waiting is async.
/// The wrapper uses `exec`, so terminating this process terminates llama-server itself.
public final class LLMServerController: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var logHandle: FileHandle?
    private var logURL: URL?

    public init() {}

    deinit {
        stop()
    }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return process?.isRunning ?? false
    }

    public var logPath: String? {
        lock.lock()
        defer { lock.unlock() }
        return logURL?.path
    }

    public func start(config: LLMConfig, logsDirectory: URL) throws {
        lock.lock()
        defer { lock.unlock() }

        guard process == nil else { return }
        guard FileManager.default.isExecutableFile(atPath: config.executable.path) else {
            throw LLMServerError.launcherMissing(config.executable)
        }

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
        let logURL = logsDirectory.appendingPathComponent("llm-server.log")
        if !fileManager.fileExists(atPath: logURL.path) {
            fileManager.createFile(atPath: logURL.path, contents: nil)
        }

        let handle = try FileHandle(forWritingTo: logURL)
        try handle.seekToEnd()

        let child = Process()
        child.executableURL = config.executable
        child.arguments = config.serverArguments
        child.standardOutput = handle
        child.standardError = handle

        do {
            try child.run()
        } catch {
            try? handle.close()
            throw LLMServerError.launchFailed(error.localizedDescription)
        }

        self.process = child
        self.logHandle = handle
        self.logURL = logURL
        Log.info(.llm, "llm server started (pid \(child.processIdentifier))")
    }

    /// Polls `/v1/models` until the server answers or the deadline passes.
    public func waitForHealth(
        config: LLMConfig,
        timeout: TimeInterval = 90
    ) async -> LLMHealth {
        let client = LLMClient(config: config)
        let deadline = Date().addingTimeInterval(timeout)
        var last = LLMHealth.down(reason: "no response yet")

        while Date() < deadline {
            guard isRunning else {
                let location = logPath ?? "logs/llm-server.log"
                return .down(reason: "llm exited before becoming healthy; see \(location)")
            }
            last = await client.health()
            if last.isUp {
                return last
            }
            try? await Task.sleep(for: .milliseconds(400))
        }

        return .down(
            reason: "timed out after \(Int(timeout))s; \(last.reason ?? "no response")"
        )
    }

    public func stop() {
        lock.lock()
        let child = process
        let handle = logHandle
        process = nil
        logHandle = nil
        logURL = nil
        lock.unlock()

        guard let child else { return }
        if child.isRunning {
            child.terminate()
        }

        let deadline = Date().addingTimeInterval(5)
        while child.isRunning && Date() < deadline {
            usleep(100_000)
        }
        if child.isRunning {
            kill(child.processIdentifier, SIGKILL)
            child.waitUntilExit()
        }
        try? handle?.close()
        Log.info(.llm, "llm server stopped")
    }
}
