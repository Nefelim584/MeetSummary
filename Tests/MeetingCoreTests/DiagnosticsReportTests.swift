import Foundation
import MeetingCore
import Testing

@Suite("Diagnostics report")
struct DiagnosticsReportTests {
    @Test func encodesRedactedMetadataWithoutSecrets() throws {
        let settings = AppSettingsSnapshot(
            vaultPath: "~/Documents/Obsidian",
            llmPort: 8_090,
            llmContext: 16_384,
            autoStartLLM: true,
            deleteAudioAfterExport: false,
            deleteAudioAfterTranscription: true,
            asrEngine: "parakeet-tdt-0.6b-v3",
            languageHint: "auto",
            liveCaptionsEnabled: true,
            notionParentPageID: "page-id",
            notionCloudExportEnabled: false
        )
        let report = DiagnosticsReport(
            macOSVersion: "15.0",
            architecture: "arm64",
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            freeDiskBytes: 100 * 1_000_000_000,
            meetingCount: 3,
            modelPresence: .init(parakeet: true, diarization: true, vad: true),
            settings: settings,
            paths: .init(
                appSupport: "/tmp/app-support",
                recordings: "/tmp/recordings",
                models: "/tmp/models",
                logs: "/tmp/logs",
                vault: "/tmp/vault"
            )
        )

        let data = try report.encoded()
        let json = try #require(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        #expect(json["meetingCount"] as? Int == 3)
        #expect(json["appVersion"] as? String == "1.0.0")
        #expect(json["transcript"] == nil)
        #expect(json["segments"] == nil)

        let settingsJSON = try #require(json["settings"] as? [String: Any])
        #expect(settingsJSON["vaultPath"] as? String == "~/Documents/Obsidian")
        #expect(settingsJSON["notionParentPageID"] as? String == "page-id")
        #expect(settingsJSON["notionToken"] == nil)

        let models = try #require(json["modelPresence"] as? [String: Any])
        #expect(models["parakeet"] as? Bool == true)
        let notes = try #require(json["notes"] as? [String])
        #expect(notes.contains { $0.contains("redacted") })
    }

    @Test func copiesOnlyMeetLogsAndExcludesLLMServerLog() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryDiagTests-\(UUID().uuidString)", isDirectory: true)
        let logs = root.appendingPathComponent("Logs", isDirectory: true)
        let dest = root.appendingPathComponent("StagedLogs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("app log".utf8).write(to: logs.appendingPathComponent("meet.log"))
        try Data("rotated log".utf8).write(to: logs.appendingPathComponent("meet.log.1"))
        try Data("PROMPT WITH SECRET TRANSCRIPT".utf8).write(
            to: logs.appendingPathComponent("llm-server.log")
        )
        try Data("OLD PROMPT".utf8).write(
            to: logs.appendingPathComponent("llm-server.log.1")
        )
        try Data("other".utf8).write(to: logs.appendingPathComponent("unrelated.txt"))

        let count = try DiagnosticsReport.copyRedactedLogs(from: logs, to: dest)
        #expect(count == 2)
        #expect(FileManager.default.fileExists(atPath: dest.appendingPathComponent("meet.log").path))
        #expect(FileManager.default.fileExists(atPath: dest.appendingPathComponent("meet.log.1").path))
        #expect(!FileManager.default.fileExists(atPath: dest.appendingPathComponent("llm-server.log").path))
        #expect(!FileManager.default.fileExists(atPath: dest.appendingPathComponent("llm-server.log.1").path))
        #expect(!FileManager.default.fileExists(atPath: dest.appendingPathComponent("unrelated.txt").path))

        let zipURL = root.appendingPathComponent("diagnostics.zip")
        try await DiagnosticsReport.archiveDirectory(dest, to: zipURL)
        #expect(FileManager.default.fileExists(atPath: zipURL.path))
    }
}
