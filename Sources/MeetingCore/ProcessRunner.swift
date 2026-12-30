import Darwin
import Foundation

public struct ProcessResult: Sendable, Equatable {
    public let executable: URL
    public let arguments: [String]
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool
    public let cancelled: Bool
    public let outputTruncated: Bool

    public init(
        executable: URL,
        arguments: [String],
        exitCode: Int32,
        stdout: String,
        stderr: String,
        timedOut: Bool,
        cancelled: Bool = false,
        outputTruncated: Bool = false
    ) {
        self.executable = executable
        self.arguments = arguments
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
        self.cancelled = cancelled
        self.outputTruncated = outputTruncated
    }

    public var succeeded: Bool {
        !timedOut && !cancelled && exitCode == 0
    }

    public var combinedOutput: String {
        switch (stdout.isEmpty, stderr.isEmpty) {
        case (true, true): return ""
        case (true, false): return stderr
        case (false, true): return stdout
        case (false, false): return stdout + "\n" + stderr
        }
    }
}

public protocol ProcessRunning: Sendable {
    func run(
        executable: URL,
        arguments: [String],
        environment: [String: String]?,
        timeout: TimeInterval
    ) async -> ProcessResult
}

public struct ProcessRunner: ProcessRunning {
    /// Default per-stream capture cap (4 MiB). Excess bytes are still drained to EOF
    /// so child processes never block on a full kernel pipe buffer.
    public static let defaultMaxOutputBytes = 4 * 1024 * 1024

    public let maxOutputBytes: Int

    public init(maxOutputBytes: Int = ProcessRunner.defaultMaxOutputBytes) {
        self.maxOutputBytes = max(0, maxOutputBytes)
    }

    public func run(
        executable: URL,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        timeout: TimeInterval = 10
    ) async -> ProcessResult {
        await run(
            executable: executable,
            arguments: arguments,
            environment: environment,
            timeout: timeout,
            maxOutputBytes: maxOutputBytes
        )
    }

    public func run(
        executable: URL,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        timeout: TimeInterval = 10,
        maxOutputBytes: Int
    ) async -> ProcessResult {
        let controller = ProcessController()
        let byteCap = max(0, maxOutputBytes)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let result = Self.execute(
                        executable: executable,
                        arguments: arguments,
                        environment: environment,
                        timeout: timeout,
                        maxOutputBytes: byteCap,
                        controller: controller
                    )
                    continuation.resume(returning: result)
                }
            }
        } onCancel: {
            controller.cancel()
        }
    }

    /// Synchronous variant sharing the exact same concurrent pipe draining, byte cap,
    /// and race-free timeout/SIGKILL teardown as `run(...)`.
    public static func runSync(
        executable: URL,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        timeout: TimeInterval = 60,
        maxOutputBytes: Int = ProcessRunner.defaultMaxOutputBytes
    ) -> ProcessResult {
        execute(
            executable: executable,
            arguments: arguments,
            environment: environment,
            timeout: timeout,
            maxOutputBytes: max(0, maxOutputBytes),
            controller: ProcessController()
        )
    }

    private static func execute(
        executable: URL,
        arguments: [String],
        environment: [String: String]?,
        timeout: TimeInterval,
        maxOutputBytes: Int,
        controller: ProcessController
    ) -> ProcessResult {
        if controller.isCancelledBeforeStart() {
            return ProcessResult(
                executable: executable,
                arguments: arguments,
                exitCode: -1,
                stdout: "",
                stderr: "Process cancelled.",
                timedOut: false,
                cancelled: true
            )
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in
                new
            }
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let attached = controller.prepareLaunch(process)
        guard attached else {
            try? stdoutPipe.fileHandleForReading.close()
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForWriting.close()
            return ProcessResult(
                executable: executable,
                arguments: arguments,
                exitCode: -1,
                stdout: "",
                stderr: "Process cancelled.",
                timedOut: false,
                cancelled: true
            )
        }

        do {
            try process.run()
        } catch {
            controller.markExited()
            try? stdoutPipe.fileHandleForReading.close()
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForWriting.close()
            return ProcessResult(
                executable: executable,
                arguments: arguments,
                exitCode: -1,
                stdout: "",
                stderr: error.localizedDescription,
                timedOut: false
            )
        }

        // Close parent copies of write descriptors immediately so readers observe EOF cleanly.
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()

        // If cancel arrived right during `process.run()`, terminate immediately now that PID exists.
        controller.markStartedAndStartTimeout(timeout: max(0.05, timeout))

        let stdoutBox = StreamCaptureBox()
        let stderrBox = StreamCaptureBox()
        let stdoutHandle = HandleBox(stdoutPipe.fileHandleForReading)
        let stderrHandle = HandleBox(stderrPipe.fileHandleForReading)

        let readers = DispatchGroup()
        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            let (data, truncated) = Self.drain(
                handle: stdoutHandle.handle,
                maxBytes: maxOutputBytes
            )
            stdoutBox.set(data, truncated: truncated)
            readers.leave()
        }
        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            let (data, truncated) = Self.drain(
                handle: stderrHandle.handle,
                maxBytes: maxOutputBytes
            )
            stderrBox.set(data, truncated: truncated)
            readers.leave()
        }

        process.waitUntilExit()
        controller.markExited()
        readers.wait()

        let out = stdoutBox.get()
        let err = stderrBox.get()
        let state = controller.finalState()

        return ProcessResult(
            executable: executable,
            arguments: arguments,
            exitCode: process.terminationStatus,
            stdout: String(decoding: out.data, as: UTF8.self),
            stderr: String(decoding: err.data, as: UTF8.self),
            timedOut: state.timedOut,
            cancelled: state.cancelled,
            outputTruncated: out.truncated || err.truncated
        )
    }

    /// Reads until EOF using throwing `FileHandle.read(upToCount:)` (no ObjC exceptions).
    /// Retains at most `maxBytes` while draining any remaining bytes so the child never stalls.
    private static func drain(handle: FileHandle, maxBytes: Int) -> (Data, Bool) {
        defer { try? handle.close() }
        var captured = Data()
        var truncated = false
        let chunkSize = 65_536

        while true {
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: chunkSize)
            } catch {
                break
            }
            guard let chunk, !chunk.isEmpty else { break }

            if captured.count < maxBytes {
                let remaining = maxBytes - captured.count
                if chunk.count <= remaining {
                    captured.append(chunk)
                } else {
                    captured.append(chunk.prefix(remaining))
                    truncated = true
                }
            } else {
                truncated = true
            }
        }
        return (captured, truncated)
    }
}

private final class ProcessController: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var started = false
    private var exited = false
    private var timedOut = false
    private var cancelled = false
    private var terminationScheduled = false
    private var timeoutTimer: DispatchSourceTimer?
    private var killTimer: DispatchSourceTimer?

    func isCancelledBeforeStart() -> Bool {
        lock.withLock { cancelled }
    }

    func prepareLaunch(_ process: Process) -> Bool {
        lock.withLock {
            guard !cancelled else { return false }
            self.process = process
            return true
        }
    }

    func markStartedAndStartTimeout(timeout: TimeInterval) {
        let shouldTerminateNow: Process? = lock.withLock {
            started = true
            if cancelled {
                if !terminationScheduled {
                    terminationScheduled = true
                    scheduleKillTimerLocked(graceSeconds: 0.5)
                    return process
                }
                return nil
            }
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler { [weak self] in
                self?.triggerTimeout()
            }
            timeoutTimer = timer
            timer.resume()
            return nil
        }
        shouldTerminateNow?.terminate()
    }

    func cancel() {
        let target: Process? = lock.withLock {
            guard !exited else { return nil }
            cancelled = true
            guard started, !terminationScheduled else { return nil }
            terminationScheduled = true
            timeoutTimer?.cancel()
            timeoutTimer = nil
            scheduleKillTimerLocked(graceSeconds: 0.5)
            return process
        }
        target?.terminate()
    }

    private func triggerTimeout() {
        let target: Process? = lock.withLock {
            guard !exited else { return nil }
            timedOut = true
            guard started, !terminationScheduled else { return nil }
            terminationScheduled = true
            timeoutTimer?.cancel()
            timeoutTimer = nil
            scheduleKillTimerLocked(graceSeconds: 2.0)
            return process
        }
        target?.terminate()
    }

    private func scheduleKillTimerLocked(graceSeconds: TimeInterval) {
        killTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + graceSeconds)
        timer.setEventHandler { [weak self] in
            self?.forceKillIfStillRunning()
        }
        killTimer = timer
        timer.resume()
    }

    private func forceKillIfStillRunning() {
        lock.withLock {
            guard !exited, let process, process.isRunning else { return }
            let pid = process.processIdentifier
            if pid > 0 {
                kill(pid, SIGKILL)
            }
        }
    }

    func markExited() {
        lock.withLock {
            exited = true
            timeoutTimer?.cancel()
            timeoutTimer = nil
            killTimer?.cancel()
            killTimer = nil
        }
    }

    func finalState() -> (timedOut: Bool, cancelled: Bool) {
        lock.withLock { (timedOut, cancelled) }
    }
}

private final class HandleBox: @unchecked Sendable {
    let handle: FileHandle

    init(_ handle: FileHandle) {
        self.handle = handle
    }
}

private final class StreamCaptureBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var truncated = false

    func set(_ value: Data, truncated: Bool) {
        lock.withLock {
            self.data = value
            self.truncated = truncated
        }
    }

    func get() -> (data: Data, truncated: Bool) {
        lock.withLock { (data, truncated) }
    }
}
