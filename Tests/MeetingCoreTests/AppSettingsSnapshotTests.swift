import Foundation
import MeetingCore
import Testing

@Suite("App settings snapshot")
struct AppSettingsSnapshotTests {
    @Test func roundTripsAndValidates() throws {
        let snapshot = AppSettingsSnapshot(
            vaultPath: "  ~/Documents/Meetings  ",
            llmPort: 9_090,
            llmContext: 16_384,
            autoStartLLM: true,
            deleteAudioAfterExport: false,
            deleteAudioAfterTranscription: true,
            asrEngine: "",
            languageHint: "",
            liveCaptionsEnabled: true,
            notionParentPageID: "  page-id  ",
            notionCloudExportEnabled: true
        )

        let decoded = try AppSettingsSnapshot.decode(snapshot.encoded())
        #expect(decoded.vaultPath == "~/Documents/Meetings")
        #expect(decoded.notionParentPageID == "page-id")
        #expect(decoded.asrEngine == AppSettingsSnapshot.defaultASREngine)
        #expect(decoded.languageHint == AppSettingsSnapshot.defaultLanguageHint)
        #expect(decoded.llmPort == 9_090)
        #expect(decoded.llmContext == 16_384)
        #expect(decoded.liveCaptionsEnabled)
        #expect(decoded.notionCloudExportEnabled)
        #expect(decoded.schemaVersion == AppSettingsSnapshot.currentSchemaVersion)
    }

    @Test func clampsOutOfRangeValues() {
        let snapshot = AppSettingsSnapshot(
            vaultPath: "",
            llmPort: -1,
            llmContext: 999_999,
            autoStartLLM: false,
            deleteAudioAfterExport: false,
            deleteAudioAfterTranscription: false,
            asrEngine: "parakeet",
            languageHint: "ru",
            liveCaptionsEnabled: false,
            notionParentPageID: "",
            notionCloudExportEnabled: false
        ).validated()

        #expect(snapshot.llmPort == 1_024)
        #expect(snapshot.llmContext == 65_536)
        #expect(snapshot.asrEngine == "parakeet")
        #expect(snapshot.languageHint == "ru")
    }

    @Test func rejectsFutureSchema() throws {
        var snapshot = try AppSettingsSnapshot.decode(
            AppSettingsSnapshot(
                vaultPath: "",
                llmPort: 8_090,
                llmContext: 16_384,
                autoStartLLM: true,
                deleteAudioAfterExport: false,
                deleteAudioAfterTranscription: false,
                asrEngine: "parakeet",
                languageHint: "auto",
                liveCaptionsEnabled: false,
                notionParentPageID: "",
                notionCloudExportEnabled: false
            ).encoded()
        )
        snapshot.schemaVersion = AppSettingsSnapshot.currentSchemaVersion + 1
        let data = try JSONEncoder().encode(snapshot)

        do {
            _ = try AppSettingsSnapshot.decode(data)
            Issue.record("expected unsupported version")
        } catch let error as AppSettingsSnapshotError {
            if case .unsupportedVersion = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        }
    }

    @Test func rejectsMalformedJSON() {
        do {
            _ = try AppSettingsSnapshot.decode(Data("not json".utf8))
            Issue.record("expected decode failure")
        } catch let error as AppSettingsSnapshotError {
            if case .decodeFailed = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }
}
