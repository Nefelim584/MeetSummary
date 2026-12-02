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
