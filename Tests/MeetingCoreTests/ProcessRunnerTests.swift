import Foundation
import MeetingCore
import Testing

@Suite("Process runner")
struct ProcessRunnerTests {
    @Test func capturesStdoutAndExitCode() async {
        let result = await ProcessRunner().run(
            executable: URL(fileURLWithPath: "/bin/echo"),
            arguments: ["hello"],
            timeout: 5
        )
        #expect(result.exitCode == 0)
        #expect(result.stdout == "hello\n")
        #expect(!result.timedOut)
        #expect(!result.cancelled)
        #expect(!result.outputTruncated)
        #expect(result.succeeded)
    }

    @Test func terminatesOnTimeout() async {
        let result = await ProcessRunner().run(
            executable: URL(fileURLWithPath: "/bin/sleep"),
            arguments: ["5"],
            timeout: 0.5
        )
        #expect(result.timedOut)
        #expect(!result.succeeded)
    }

    @Test func handlesLargeStderrWithoutDeadlock() async {
        // Emit 256 KiB (> 64 KiB kernel pipe buffer) to stderr and stdout simultaneously.
        let script = """
            i=0
            chunk="$(printf '%01024d' 0)"
            while [ $i -lt 256 ]; do
                printf '%s' "$chunk" >&2
                i=$((i + 1))
            done
            printf 'done'
            """
        let result = await ProcessRunner().run(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", script],
            timeout: 10
        )
        #expect(result.succeeded)
        #expect(result.stdout == "done")
        #expect(result.stderr.utf8.count == 256 * 1024)
        #expect(!result.outputTruncated)
    }

    @Test func enforcesOutputByteCapWithoutStallingChild() async {
        let script = """
            i=0
            chunk="$(printf '%01024d' 0)"
            while [ $i -lt 128 ]; do
                printf '%s' "$chunk" >&2
                i=$((i + 1))
            done
            """
        let result = await ProcessRunner(maxOutputBytes: 4_096).run(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", script],
            timeout: 10
        )
        #expect(result.succeeded)
        #expect(result.outputTruncated)
        #expect(result.stderr.utf8.count == 4_096)
    }

    @Test func cancelsSubprocessWhenTaskIsCancelled() async {
        let started = Date()
        let task = Task {
            await ProcessRunner().run(
                executable: URL(fileURLWithPath: "/bin/sleep"),
                arguments: ["30"],
                timeout: 30
            )
        }

        try? await Task.sleep(for: .milliseconds(150))
        task.cancel()
        let result = await task.value
        let elapsed = Date().timeIntervalSince(started)

        #expect(result.cancelled)
        #expect(!result.succeeded)
        #expect(elapsed < 5.0)
    }
}
