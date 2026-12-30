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

    private static let ioQueue = DispatchQueue(
        label: "com.nefelim584.MeetSummary.process-io",
        qos: .userInitiated
    )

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
                Self.executeAsync(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    timeout: timeout,
                    maxOutputBytes: byteCap,
                    controller: controller
                ) { result in
                    continuation.resume(returning: result)
                }
            }
        } onCancel: {
            controller.cancel()
        }
    }

    /// Synchronous variant sharing the exact same non-blocking pipe draining, byte cap,
    /// and race-free timeout/SIGKILL teardown as `run(...)`.
    public static func runSync(
        executable: URL,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        timeout: TimeInterval = 60,
        maxOutputBytes: Int = ProcessRunner.defaultMaxOutputBytes
    ) -> ProcessResult {
        let semaphore = DispatchSemaphore(value: 0)
        let resultBox = ResultBox()
        executeAsync(
            executable: executable,
            arguments: arguments,
            environment: environment,
            timeout: timeout,
            maxOutputBytes: max(0, maxOutputBytes),
            controller: ProcessController()
        ) { result in
            resultBox.set(result)
            semaphore.signal()
        }
        semaphore.wait()
        return resultBox.get()!
    }

    private static func executeAsync(
        executable: URL,
        arguments: [String],
        environment: [String: String]?,
        timeout: TimeInterval,
        maxOutputBytes: Int,
        controller: ProcessController,
        completion: @escaping @Sendable (ProcessResult) -> Void
    ) {
        if controller.isCancelledBeforeStart() {
            completion(
                ProcessResult(
                    executable: executable,
                    arguments: arguments,
                    exitCode: -1,
                    stdout: "",
                    stderr: "Process cancelled.",
                    timedOut: false,
                    cancelled: true
                )
            )
            return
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
            completion(
                ProcessResult(
                    executable: executable,
                    arguments: arguments,
                    exitCode: -1,
                    stdout: "",
                    stderr: "Process cancelled.",
                    timedOut: false,
                    cancelled: true
                )
            )
            return
        }

        let group = DispatchGroup()
        let stdoutBox = StreamCaptureBox()
        let stderrBox = StreamCaptureBox()
        let exitCodeBox = ExitCodeBox()

        group.enter()
        process.terminationHandler = { finished in
            exitCodeBox.set(finished.terminationStatus)
            controller.markExited()
            group.leave()
        }

        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            controller.markExited()
            group.leave()
            try? stdoutPipe.fileHandleForReading.close()
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForWriting.close()
            completion(
                ProcessResult(
                    executable: executable,
                    arguments: arguments,
                    exitCode: -1,
                    stdout: "",
                    stderr: error.localizedDescription,
                    timedOut: false
                )
            )
            return
        }

        // Close parent copies of write descriptors immediately so readers observe EOF cleanly.
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()

        // If cancel arrived right during `process.run()`, terminate immediately now that PID exists.
        controller.markStartedAndStartTimeout(timeout: max(0.05, timeout))

        // Drain stdout and stderr with non-blocking DispatchSourceRead on a dedicated queue so
        // waiting children never consume GCD global worker threads.
        startNonBlockingDrain(
            handle: stdoutPipe.fileHandleForReading,
            maxBytes: maxOutputBytes,
            into: stdoutBox,
            group: group
        )
        startNonBlockingDrain(
            handle: stderrPipe.fileHandleForReading,
            maxBytes: maxOutputBytes,
            into: stderrBox,
            group: group
        )

        group.notify(queue: ioQueue) {
            let out = stdoutBox.get()
            let err = stderrBox.get()
            let state = controller.finalState()
            completion(
                ProcessResult(
                    executable: executable,
                    arguments: arguments,
                    exitCode: exitCodeBox.get(),
                    stdout: String(decoding: out.data, as: UTF8.self),
                    stderr: String(decoding: err.data, as: UTF8.self),
                    timedOut: state.timedOut,
                    cancelled: state.cancelled,
                    outputTruncated: out.truncated || err.truncated
                )
            )
        }
    }

    private static func startNonBlockingDrain(
        handle: FileHandle,
        maxBytes: Int,
        into box: StreamCaptureBox,
        group: DispatchGroup
    ) {
        group.enter()
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        let handleBox = HandleBox(handle)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        let state = NonBlockingDrainState(maxBytes: maxBytes)

        source.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while true {
                let count = buffer.withUnsafeMutableBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return 0 }
                    return Darwin.read(fd, base, raw.count)
                }
                if count > 0 {
                    state.append(buffer, count: count)
                } else if count == 0 {
                    source.cancel()
                    return
                } else {
                    let err = errno
                    if err == EINTR {
                        continue
                    }
                    if err == EAGAIN || err == EWOULDBLOCK {
                        return
                    }
                    source.cancel()
                    return
                }
            }
        }

        source.setCancelHandler {
            let (data, truncated) = state.finish()
            box.set(data, truncated: truncated)
            try? handleBox.handle.close()
            group.leave()
        }

        source.resume()
    }
}

private final class NonBlockingDrainState: @unchecked Sendable {
    private let maxBytes: Int
    private var captured = Data()
    private var truncated = false

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    func append(_ buffer: [UInt8], count: Int) {
        if captured.count < maxBytes {
            let remaining = maxBytes - captured.count
            if count <= remaining {
                captured.append(buffer, count: count)
            } else {
                captured.append(buffer, count: remaining)
                truncated = true
            }
        } else {
            truncated = true
        }
    }

    func finish() -> (Data, Bool) {
        (captured, truncated)
    }
}

private final class ExitCodeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var code: Int32 = -1

    func set(_ value: Int32) {
        lock.withLock { code = value }
    }

    func get() -> Int32 {
        lock.withLock { code }
    }
}

private final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var result: ProcessResult?

    func set(_ value: ProcessResult) {
        lock.withLock { result = value }
    }

    func get() -> ProcessResult? {
        lock.withLock { result }
    }
}

private final class ProcessController: @unchecked Sendable {
    private static let timerQueue = DispatchQueue(
        label: "com.nefelim584.MeetSummary.process-timer",
        qos: .userInitiated
    )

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
            let timer = DispatchSource.makeTimerSource(queue: Self.timerQueue)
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
        let timer = DispatchSource.makeTimerSource(queue: Self.timerQueue)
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
