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

/// Owns one `llm -s` child process. Starting is synchronous; health-waiting and
/// normal shutdown are async. The wrapper uses `exec`, so terminating this
/// process terminates llama-server itself.
public final class LLMServerController: @unchecked Sendable {
    public static let defaultMaxLogBytes = 5 * 1024 * 1024

    private let lock = NSLock()
    private var process: Process?
    private var stoppingEntries: [ShutdownEntry] = []
    private var logHandle: FileHandle?
    private var logURL: URL?

    public init() {}

    deinit {
        terminateImmediately()
    }

    public var isRunning: Bool {
        lock.withLock {
            process?.isRunning ?? false
        }
    }

    public var logPath: String? {
        lock.withLock {
            logURL?.path
        }
    }

    public func start(
        config: LLMConfig,
        logsDirectory: URL,
        maxLogBytes: Int = LLMServerController.defaultMaxLogBytes
    ) throws {
        lock.lock()
        defer { lock.unlock() }

        if let existing = process {
            if existing.isRunning {
                return
            }
            // Previous child exited or crashed; release stale handles so restart succeeds.
            try? logHandle?.close()
            process = nil
            logHandle = nil
            logURL = nil
        }

        guard FileManager.default.isExecutableFile(atPath: config.executable.path) else {
            throw LLMServerError.launcherMissing(config.executable)
        }

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
        let logURL = logsDirectory.appendingPathComponent("llm-server.log")
        Self.rotateLogIfNeeded(at: logURL, maxBytes: max(1024, maxLogBytes))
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
            if Task.isCancelled {
                return .down(reason: "cancelled")
            }
            guard isRunning else {
                let location = logPath ?? "logs/llm-server.log"
                return .down(reason: "llm exited before becoming healthy; see \(location)")
            }
            last = await client.health()
            if last.isUp {
                return last
            }
            do {
                try await Task.sleep(for: .milliseconds(400))
            } catch {
                return .down(reason: "cancelled")
            }
        }

        return .down(
            reason: "timed out after \(Int(timeout))s; \(last.reason ?? "no response")"
        )
    }

    /// Gracefully stops the server without blocking the caller's thread. Safe to
    /// call even from a cancelled task: waits inside an uncancelled utility task.
    public func stopAsync(gracePeriod: TimeInterval = 5) async {
        let entry: ShutdownEntry? = lock.withLock {
            guard let child = process else { return nil }
            let handle = logHandle
            process = nil
            logHandle = nil
            logURL = nil
            let entry = ShutdownEntry(process: child, logHandle: handle)
            stoppingEntries.append(entry)
            return entry
        }
        guard let entry else { return }

        let boundedGrace = max(0.05, gracePeriod)
        await Task.detached(priority: .utility) { [weak self] in
            if entry.process.isRunning {
                entry.process.terminate()
            }
            let deadline = Date().addingTimeInterval(boundedGrace)
            while entry.process.isRunning && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if entry.process.isRunning {
                kill(entry.process.processIdentifier, SIGKILL)
                entry.process.waitUntilExit()
            }
            entry.closeLogHandle()
            self?.removeStoppingEntry(entry)
            Log.info(.llm, "llm server stopped")
        }.value
    }

    /// Synchronous shutdown for CLI defers.
    public func stop() {
        stopSynchronously(gracePeriod: 5)
    }

    /// Bounded synchronous shutdown for `applicationWillTerminate` / `deinit`.
    /// Also terminates any child still unwinding inside `stopAsync`.
    public func terminateImmediately(gracePeriod: TimeInterval = 0.5) {
        stopSynchronously(gracePeriod: max(0.05, gracePeriod))
    }

    private func stopSynchronously(gracePeriod: TimeInterval) {
        let entries: [ShutdownEntry] = lock.withLock {
            var collected = stoppingEntries
            stoppingEntries.removeAll()
            if let child = process {
                collected.append(ShutdownEntry(process: child, logHandle: logHandle))
                process = nil
                logHandle = nil
                logURL = nil
            }
            return collected
        }
        guard !entries.isEmpty else { return }

        for entry in entries where entry.process.isRunning {
            entry.process.terminate()
        }

        let deadline = Date().addingTimeInterval(gracePeriod)
        while entries.contains(where: { $0.process.isRunning }) && Date() < deadline {
            usleep(25_000)
        }

        for entry in entries {
            if entry.process.isRunning {
                kill(entry.process.processIdentifier, SIGKILL)
                entry.process.waitUntilExit()
            }
            entry.closeLogHandle()
        }
        Log.info(.llm, "llm server stopped")
    }

    private func removeStoppingEntry(_ target: ShutdownEntry) {
        lock.withLock {
            stoppingEntries.removeAll { $0 === target }
        }
    }

    private static func rotateLogIfNeeded(at logURL: URL, maxBytes: Int) {
        let fileManager = FileManager.default
        let attributes = try? fileManager.attributesOfItem(atPath: logURL.path)
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        guard size >= maxBytes else { return }

        let backup = logURL.appendingPathExtension("1")
        try? fileManager.removeItem(at: backup)
        try? fileManager.moveItem(at: logURL, to: backup)
    }
}

private final class ShutdownEntry: @unchecked Sendable {
    let process: Process
    private let lock = NSLock()
    private var logHandle: FileHandle?

    init(process: Process, logHandle: FileHandle?) {
        self.process = process
        self.logHandle = logHandle
    }

    func closeLogHandle() {
        let handle: FileHandle? = lock.withLock {
            let current = logHandle
            logHandle = nil
            return current
        }
        try? handle?.close()
    }
}
