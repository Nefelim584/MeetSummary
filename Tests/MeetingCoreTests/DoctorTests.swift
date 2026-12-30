import Foundation
import MeetingCore
import Testing

@Suite("Doctor")
struct DoctorTests {
    @Test func allChecksPass() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let xcodeApp = root.appendingPathComponent("Xcode.app", isDirectory: true)
        let developer = xcodeApp.appendingPathComponent("Contents/Developer", isDirectory: true)
        try FileManager.default.createDirectory(at: developer, withIntermediateDirectories: true)

        let models = root.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        let modelFile = models.appendingPathComponent("model.gguf")
        try Data("model".utf8).write(to: modelFile)
        try makeModelFixtures(in: models)

        let vault = root.appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(
            at: vault.appendingPathComponent(".obsidian", isDirectory: true),
            withIntermediateDirectories: true
        )

        let paths = Paths(
            appSupport: root.appendingPathComponent("app-support", isDirectory: true),
            recordings: root.appendingPathComponent("recordings", isDirectory: true),
            models: models,
            logs: root.appendingPathComponent("logs", isDirectory: true),
            vault: vault
        )
        let llm = LLMConfig(
            executable: URL(fileURLWithPath: "/bin/echo"),
            modelPath: modelFile
        )
        let context = DoctorContext(
            paths: paths,
            llmConfig: llm,
            systemInfo: SystemInfo(
                osVersion: OSVersion(major: 26, minor: 7, patch: 3),
                architecture: "arm64",
                physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
                freeDiskBytes: 100 * 1_000_000_000,
                xcodeAppURL: xcodeApp
            ),
            microphone: .authorized,
            runProcess: makeProcessCheck(selectedDeveloperPath: developer.path),
            checkLLMHealth: { .up(models: ["test-model"]) }
        )

        let report = await Doctor(context: context).run()
        #expect(report.summary.passed == 14)
        #expect(report.summary.warnings == 0)
        #expect(report.summary.failed == 0)
        #expect(report.summary.skipped == 0)
        #expect(report.healthy)
        #expect(report.checks.allSatisfy { $0.status == .pass })
        #expect(report.humanReadable().contains("Summary: 14 passed"))
        #expect(report.humanReadable().contains("Result: OK"))
    }

    @Test func failuresAndWarningsAreReported() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        func writeFile(_ url: URL) throws {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("not a directory".utf8).write(to: url)
        }

        let models = root.appendingPathComponent("models")
        let recordings = root.appendingPathComponent("recordings")
        let logs = root.appendingPathComponent("logs")
        let vault = root.appendingPathComponent("vault")
        try writeFile(models)
        try writeFile(recordings)
        try writeFile(logs)
        try writeFile(vault)

        let paths = Paths(
            appSupport: root,
            recordings: recordings,
            models: models,
            logs: logs,
            vault: vault
        )
        let llm = LLMConfig(
            executable: root.appendingPathComponent("missing-llm"),
            modelPath: root.appendingPathComponent("missing.gguf")
        )
        let context = DoctorContext(
            paths: paths,
            llmConfig: llm,
            systemInfo: SystemInfo(
                osVersion: OSVersion(major: 14, minor: 0, patch: 0),
                architecture: "x86_64",
                physicalMemoryBytes: 4 * 1024 * 1024 * 1024,
                freeDiskBytes: 1_000_000_000,
                xcodeAppURL: nil
            ),
            microphone: .denied,
            systemAudio: .denied,
            runProcess: { executable, arguments, _, _ in
                ProcessResult(
                    executable: executable,
                    arguments: arguments,
                    exitCode: 1,
                    stdout: "",
                    stderr: "unavailable",
                    timedOut: false
                )
            },
            checkLLMHealth: { .down(reason: "connection refused") }
        )

        let report = await Doctor(context: context).run()
        func status(_ id: String) -> CheckStatus? {
            report.checks.first { $0.id == id }?.status
        }

        #expect(status("os.version") == .fail)
        #expect(status("cpu.architecture") == .warn)
        #expect(status("memory") == .fail)
        #expect(status("disk.free") == .fail)
        #expect(status("xcode") == .skipped)
        #expect(status("microphone") == .fail)
        #expect(status("system.audio") == .fail)
        #expect(status("llm.binary") == .fail)
        #expect(status("models") == .fail)
        #expect(status("llm.endpoint") == .warn)
        #expect(status("paths.recordings") == .fail)
        #expect(status("paths.logs") == .fail)
        #expect(status("vault") == .fail)
        #expect(report.summary.failed == 10)
        #expect(report.summary.warnings == 2)
        #expect(report.summary.skipped == 1)
        #expect(!report.healthy)
    }

    @Test func checksCustomLLMPresetAndTreatsMissingXcodeAsNonFatal() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let models = root.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        let modelFile = models.appendingPathComponent("model.gguf")
        try Data("model".utf8).write(to: modelFile)
        try makeModelFixtures(in: models)

        let vault = root.appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(
            at: vault.appendingPathComponent(".obsidian", isDirectory: true),
            withIntermediateDirectories: true
        )

        let paths = Paths(
            appSupport: root.appendingPathComponent("app-support", isDirectory: true),
            recordings: root.appendingPathComponent("recordings", isDirectory: true),
            models: models,
            logs: root.appendingPathComponent("logs", isDirectory: true),
            vault: vault
        )
        let llm = LLMConfig(
            executable: URL(fileURLWithPath: "/bin/echo"),
            preset: "-CustomPreset",
            modelPath: modelFile
        )
        let context = DoctorContext(
            paths: paths,
            llmConfig: llm,
            systemInfo: SystemInfo(
                osVersion: OSVersion(major: 26, minor: 7, patch: 3),
                architecture: "arm64",
                physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
                freeDiskBytes: 100 * 1_000_000_000,
                xcodeAppURL: nil
            ),
            microphone: .authorized,
            systemAudio: .notDetermined,
            runProcess: { executable, arguments, _, _ in
                switch executable.lastPathComponent {
                case "xcode-select":
                    return ProcessResult(
                        executable: executable,
                        arguments: arguments,
                        exitCode: 0,
                        stdout: "/Library/Developer/CommandLineTools\n",
                        stderr: "",
                        timedOut: false
                    )
                default:
                    return ProcessResult(
                        executable: executable,
                        arguments: arguments,
                        exitCode: 0,
                        stdout: "Usage:\n  llm.sh -s -CustomPreset\n",
                        stderr: "",
                        timedOut: false
                    )
                }
            },
            checkLLMHealth: { .up(models: ["custom-model"]) }
        )

        let report = await Doctor(context: context).run()
        #expect(report.healthy)
        #expect(report.checks.first { $0.id == "xcode" }?.status == .skipped)
        #expect(report.checks.first { $0.id == "system.audio" }?.status == .warn)
        let llmCheck = try #require(report.checks.first { $0.id == "llm.binary" })
        #expect(llmCheck.status == .pass)
        #expect(llmCheck.detail.contains("-CustomPreset"))
    }

    private func makeProcessCheck(selectedDeveloperPath: String) -> DoctorContext.ProcessCheck {
        { executable, arguments, _, _ in
            switch executable.lastPathComponent {
            case "xcode-select":
                return ProcessResult(
                    executable: executable,
                    arguments: arguments,
                    exitCode: 0,
                    stdout: selectedDeveloperPath + "\n",
                    stderr: "",
                    timedOut: false
                )
            case "xcodebuild":
                return ProcessResult(
                    executable: executable,
                    arguments: arguments,
                    exitCode: 0,
                    stdout: "Xcode 27.2\nBuild version 27B52\n",
                    stderr: "",
                    timedOut: false
                )
            default:
                return ProcessResult(
                    executable: executable,
                    arguments: arguments,
                    exitCode: 0,
                    stdout: "Usage:\n  llm.sh (-s | -l) -Q4u [options]\n",
                    stderr: "",
                    timedOut: false
                )
            }
        }
    }

    private func makeModelFixtures(in models: URL) throws {
        let parakeet = models.appendingPathComponent(
            "parakeet-tdt-0.6b-v3-coreml",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: parakeet, withIntermediateDirectories: true)
        for name in [
            "Encoder.mlmodelc",
            "Decoder.mlmodelc",
            "JointDecision.mlmodelc",
            "Preprocessor.mlmodelc",
            "parakeet_vocab.json",
        ] {
            try Data().write(to: parakeet.appendingPathComponent(name))
        }

        let diarization = models.appendingPathComponent(
            "speaker-diarization-coreml",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: diarization,
            withIntermediateDirectories: true
        )
        for name in ["Segmentation.mlmodelc", "Embedding.mlmodelc", "PldaRho.mlmodelc", "FBank.mlmodelc"] {
            try Data().write(to: diarization.appendingPathComponent(name))
        }

        let vad = models.appendingPathComponent("silero-vad-coreml", isDirectory: true)
        try FileManager.default.createDirectory(at: vad, withIntermediateDirectories: true)
        try Data().write(
            to: vad.appendingPathComponent("silero-vad-unified-256ms-v6.0.0.mlmodelc")
        )
    }

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryDoctorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
