import Foundation
@testable import MeetingCore
import Testing

@Suite("LLM process lifecycle")
struct LLMProcessLifecycleTests {
    @Test func startsAndStopsFakeLauncher() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("fake-llm.sh")
        try "#!/bin/sh\nexec sleep 30\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: script.path
        )

        let config = LLMConfig(
            executable: script,
            host: "127.0.0.1",
            port: 1,
            modelPath: URL(fileURLWithPath: "/tmp/model.gguf")
        )
        let controller = LLMServerController()
        try controller.start(config: config, logsDirectory: root.appendingPathComponent("logs"))
        #expect(controller.isRunning)
        #expect(controller.logPath != nil)
        controller.stop()
        #expect(!controller.isRunning)
    }

    @Test func reportsMissingLauncher() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = LLMConfig(
            executable: root.appendingPathComponent("missing"),
            modelPath: root.appendingPathComponent("model.gguf")
        )
        let controller = LLMServerController()
        do {
            try controller.start(config: config, logsDirectory: root)
            Issue.record("expected launcherMissing")
        } catch let error as LLMServerError {
            if case .launcherMissing = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        }
    }

    @Test func healthWaitTimesOutWhenNoServerAnswers() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("fake-llm.sh")
        try "#!/bin/sh\nexec sleep 30\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: script.path
        )
        let config = LLMConfig(
            executable: script,
            host: "127.0.0.1",
            port: 1,
            modelPath: URL(fileURLWithPath: "/tmp/model.gguf")
        )
        let controller = LLMServerController()
        defer { controller.stop() }
        try controller.start(config: config, logsDirectory: root)

        let health = await controller.waitForHealth(config: config, timeout: 0.3)
        #expect(!health.isUp)
        #expect(health.reason?.contains("timed out") == true)
    }

    @Test func restartsAfterChildExitsAndStopsAsynchronouslyEvenIfTaskCancelled() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let exitingScript = root.appendingPathComponent("exit-now.sh")
        try "#!/bin/sh\nexit 0\n".write(to: exitingScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exitingScript.path)

        let runningScript = root.appendingPathComponent("stay-alive.sh")
        try "#!/bin/sh\nexec sleep 30\n".write(to: runningScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: runningScript.path)

        let logs = root.appendingPathComponent("logs")
        let controller = LLMServerController()
        let firstConfig = LLMConfig(
            executable: exitingScript,
            host: "127.0.0.1",
            port: 1,
            modelPath: root.appendingPathComponent("model.gguf")
        )
        try controller.start(config: firstConfig, logsDirectory: logs)

        let deadline = Date().addingTimeInterval(2)
        while controller.isRunning && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(!controller.isRunning)

        // Controller must clean up the exited handle and start a new child.
        let secondConfig = LLMConfig(
            executable: runningScript,
            host: "127.0.0.1",
            port: 1,
            modelPath: root.appendingPathComponent("model.gguf")
        )
        try controller.start(config: secondConfig, logsDirectory: logs)
        #expect(controller.isRunning)

        // Even when called from a cancelled task, stopAsync must still stop the child.
        let stopTask = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await controller.stopAsync(gracePeriod: 1)
        }
        await stopTask.value
        #expect(!controller.isRunning)
    }

    @Test func terminateImmediatelyKillsChildIgnoringSIGTERM() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let stubbornScript = root.appendingPathComponent("ignore-term.sh")
        try "#!/bin/sh\ntrap '' TERM\nwhile true; do sleep 1; done\n"
            .write(to: stubbornScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stubbornScript.path)

        let config = LLMConfig(
            executable: stubbornScript,
            host: "127.0.0.1",
            port: 1,
            modelPath: root.appendingPathComponent("model.gguf")
        )
        let controller = LLMServerController()
        try controller.start(config: config, logsDirectory: root.appendingPathComponent("logs"))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(controller.isRunning)

        let started = Date()
        controller.terminateImmediately(gracePeriod: 0.15)
        let elapsed = Date().timeIntervalSince(started)
        #expect(!controller.isRunning)
        #expect(elapsed < 2.0)
    }

    @Test func rotatesOversizedServerLogOnStart() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let logs = root.appendingPathComponent("logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let logURL = logs.appendingPathComponent("llm-server.log")
        try Data(repeating: 0x41, count: 2_048).write(to: logURL)

        let script = root.appendingPathComponent("fake-llm.sh")
        try "#!/bin/sh\nexec sleep 30\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let config = LLMConfig(
            executable: script,
            host: "127.0.0.1",
            port: 1,
            modelPath: root.appendingPathComponent("model.gguf")
        )
        let controller = LLMServerController()
        defer { controller.terminateImmediately() }
        try controller.start(config: config, logsDirectory: logs, maxLogBytes: 1_024)

        let rotated = logs.appendingPathComponent("llm-server.log.1")
        #expect(FileManager.default.fileExists(atPath: rotated.path))
        let newSize = (try? FileManager.default.attributesOfItem(atPath: logURL.path)[.size] as? NSNumber)?.intValue ?? -1
        #expect(newSize < 1_024)
    }

    @Test func waitForHealthExitsPromptlyOnCancellation() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let script = root.appendingPathComponent("fake-llm.sh")
        try "#!/bin/sh\nexec sleep 30\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let config = LLMConfig(
            executable: script,
            host: "127.0.0.1",
            port: 1,
            modelPath: root.appendingPathComponent("model.gguf")
        )
        let controller = LLMServerController()
        defer { controller.terminateImmediately() }
        try controller.start(config: config, logsDirectory: root.appendingPathComponent("logs"))

        let started = Date()
        let task = Task {
            await controller.waitForHealth(config: config, timeout: 30)
        }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        let health = await task.value

        #expect(!health.isUp)
        #expect(health.reason == "cancelled")
        #expect(Date().timeIntervalSince(started) < 2.0)
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryLLMLifecycle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

@Suite("Real LLM integration")
struct RealLLMIntegrationTests {
    @Test(
        .enabled(
            if: ProcessInfo.processInfo.environment["MEETSUM_RUN_LLM_INTEGRATION"] == "1"
        )
    )
    func localLLMResponds() async throws {
        let config = LLMConfig.live()
        let client = LLMClient(config: config)
        var controller: LLMServerController?
        var started = false
        defer { if started { controller?.stop() } }

        var health = await client.health()
        if !health.isUp {
            let server = LLMServerController()
            controller = server
            try server.start(config: config, logsDirectory: AppConfig.live().paths.logs)
            started = true
            health = await server.waitForHealth(config: config, timeout: 120)
        }
        guard health.isUp else {
            Issue.record("LLM server unavailable: \(health.reason ?? "unknown")")
            return
        }

        let result = try await client.chat(
            prompt: "Reply with the single word ok.",
            maxTokens: 8,
            timeout: 120
        )
        #expect(!result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}
