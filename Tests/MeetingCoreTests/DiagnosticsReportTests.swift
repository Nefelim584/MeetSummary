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
}
