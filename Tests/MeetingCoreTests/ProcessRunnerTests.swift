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
}
