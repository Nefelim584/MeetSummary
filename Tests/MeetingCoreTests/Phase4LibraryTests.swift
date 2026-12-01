import Foundation
@testable import MeetingCore
import Testing

@Suite("Phase 4 library")
struct Phase4LibraryTests {
    @Test func syncsLegacyMeetingsAndSupportsCRUD() throws {
        let fixture = try Phase4Fixture()
        defer { fixture.cleanup() }

        try fixture.library.syncFromDisk(recordingsDirectory: fixture.paths.recordings)
        try fixture.library.syncFromDisk(recordingsDirectory: fixture.paths.recordings)

        let meetings = try fixture.library.meetings()
        #expect(meetings.count == 1)
        let meeting = try #require(try fixture.library.meeting(id: fixture.meeting.id))
        #expect(meeting.title == "Planning / Review")
        #expect(meeting.tracks.count == 2)
        #expect(meeting.speakers.count == 2)
        #expect(Set(meeting.speakers.map(\.id)) == ["me", "spk_0"])
        #expect(meeting.participants == ["Nefelim", "Alice"])
        #expect(meeting.processingStatus == "diarized")
        #expect(meeting.transcriptPath != nil)
        #expect(meeting.notesPath == nil)
        #expect(meeting.asrVersion == "parakeet-tdt-0.6b-v3 v3")
        #expect(meeting.diarizationVersion == "pyannote community-1")

        let found = try fixture.library.find(prefix: "33333333")
        #expect(found.id == fixture.meeting.id)

        try fixture.library.updateStatus(
            meetingID: fixture.meeting.id,
            status: .failed,
            processingStatus: "failed"
        )
        let failed = try #require(try fixture.library.meeting(id: fixture.meeting.id))
        #expect(failed.status == .failed)
        #expect(failed.processingStatus == "failed")

        let reopened = try MeetingLibrary(paths: fixture.paths)
        #expect(try reopened.meetings().count == 1)
    }

    @Test func exportsToVaultAndRenamePropagates() throws {
        let fixture = try Phase4Fixture()
        defer { fixture.cleanup() }

        let result = try MeetingExportService.export(
            meeting: fixture.meeting,
            library: fixture.library,
            options: MeetingExportOptions(
                vaultDirectory: fixture.paths.vault,
                generatedAt: Phase4Fixture.generatedAt
            )
        )

        #expect(FileManager.default.fileExists(atPath: result.notesURL.path))
        #expect(FileManager.default.fileExists(atPath: result.exportURL.path))
        #expect(result.exportURL.deletingLastPathComponent().lastPathComponent == "MeetSummary")
        let exported = try String(contentsOf: result.exportURL, encoding: .utf8)
        #expect(exported.contains("source: MeetSummary"))
        #expect(exported.contains("**[00:00:01] Alice:** Hello team."))
        #expect(exported.contains("**[00:00:04] Nefelim:** Hi, thanks."))

        let afterExport = try #require(try fixture.library.meeting(id: fixture.meeting.id))
        #expect(afterExport.processingStatus == "exported")
        #expect(afterExport.artifact(.export)?.path == result.exportURL.path)
        #expect(afterExport.notesPath == result.notesURL.path)

        _ = try SpeakerStore.rename(
            speakerID: "spk_0",
            displayName: "Carol",
            in: fixture.meetingDirectory
        )
        try fixture.library.refresh(meeting: fixture.meeting)
        let refreshed = try MeetingExportService.refreshExisting(
            meeting: fixture.meeting,
            library: fixture.library
        )
        #expect(refreshed.count == 2)

        let notes = try String(contentsOf: fixture.notesURL, encoding: .utf8)
        let export = try String(contentsOf: result.exportURL, encoding: .utf8)
        #expect(notes.contains("Carol"))
        #expect(export.contains("Carol"))
        #expect(!export.contains("Alice"))
        let afterRename = try #require(try fixture.library.meeting(id: fixture.meeting.id))
        #expect(afterRename.participants.contains("Carol"))
        #expect(afterRename.speakers.first { $0.id == "spk_0" }?.displayName == "Carol")
    }

    @Test func collisionKeepsUserFileAndUsesSuffix() throws {
        let fixture = try Phase4Fixture()
        defer { fixture.cleanup() }

        let first = try MeetingExportService.export(
            meeting: fixture.meeting,
            library: fixture.library,
            options: MeetingExportOptions(vaultDirectory: fixture.paths.vault)
        )
        try Data("user content".utf8).write(to: first.exportURL)

        let second = try MeetingExportService.export(
            meeting: fixture.meeting,
            library: fixture.library,
            options: MeetingExportOptions(vaultDirectory: fixture.paths.vault)
        )

        #expect(second.exportURL != first.exportURL)
        #expect(second.exportURL.lastPathComponent.contains(" (2).md"))
        #expect(try String(contentsOf: first.exportURL, encoding: .utf8) == "user content")
        #expect(try String(contentsOf: second.exportURL, encoding: .utf8).contains("# Planning / Review"))
    }

    @Test func deleteIsSafeAndStorageIsReported() throws {
        let fixture = try Phase4Fixture()
        defer { fixture.cleanup() }

        let result = try MeetingExportService.export(
            meeting: fixture.meeting,
            library: fixture.library,
            options: MeetingExportOptions(vaultDirectory: fixture.paths.vault)
        )
        let storage = try StorageUsage.report(library: fixture.library)
        #expect(storage.meetingCount == 1)
        #expect(storage.databaseBytes > 0)
        #expect(storage.audioBytes > 0)
        #expect(storage.exportBytes > 0)

        try fixture.library.delete(
            meetingID: fixture.meeting.id,
            recordingsDirectory: fixture.paths.recordings,
            deleteFiles: false,
            deleteExport: true
        )
        #expect(FileManager.default.fileExists(atPath: fixture.meetingDirectory.path))
        #expect(!FileManager.default.fileExists(atPath: result.exportURL.path))
        #expect(try fixture.library.meeting(id: fixture.meeting.id) == nil)

        try fixture.library.syncFromDisk(recordingsDirectory: fixture.paths.recordings)
        #expect(try fixture.library.meetings().count == 1)
        try fixture.library.delete(
            meetingID: fixture.meeting.id,
            recordingsDirectory: fixture.paths.recordings,
            deleteFiles: true
        )
        #expect(!FileManager.default.fileExists(atPath: fixture.meetingDirectory.path))
        #expect(try fixture.library.meetings().isEmpty)
    }

    @Test func deleteAudioIsOptIn() throws {
        let fixture = try Phase4Fixture()
        defer { fixture.cleanup() }

        let result = try MeetingExportService.export(
            meeting: fixture.meeting,
            library: fixture.library,
            options: MeetingExportOptions(
                vaultDirectory: fixture.paths.vault,
                deleteAudio: true
            )
        )

        #expect(result.deletedAudio.count == 2)
        #expect(!FileManager.default.fileExists(
            atPath: fixture.meetingDirectory.appendingPathComponent("mic.wav").path
        ))
        #expect(!FileManager.default.fileExists(
            atPath: fixture.meetingDirectory.appendingPathComponent("system.wav").path
        ))
        #expect(FileManager.default.fileExists(atPath: result.notesURL.path))
        #expect(FileManager.default.fileExists(
            atPath: fixture.meetingDirectory.appendingPathComponent("transcript.json").path
        ))
        let storage = try StorageUsage.report(library: fixture.library)
        #expect(storage.audioBytes == 0)
    }

    @Test func markdownMatchesGoldenAndSanitizes() throws {
        let fixture = try Phase4Fixture()
        defer { fixture.cleanup() }

        let rendered = MeetingMarkdown.render(
            meeting: fixture.meeting,
            transcript: fixture.transcript,
            speakers: fixture.registry,
            generatedAt: Phase4Fixture.generatedAt
        )
        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phase4-export.md")
        let golden = try String(contentsOf: fixtureURL, encoding: .utf8)
        #expect(rendered == golden)

        #expect(MeetingMarkdown.sanitize("A/B:C?D*E|F\"G<H>") == "A-B-C-D-E-F-G-H-")
        #expect(MeetingMarkdown.sanitize("   ...   ") == "Meeting")
        #expect(MeetingMarkdown.sanitize(String(repeating: "x", count: 140)).count == 100)
        #expect(!MeetingMarkdown.sanitize("\n\n  ").contains("\n"))
    }

    @Test func atomicWriteReplacesWholeFile() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryAtomic-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: url) }

        try MeetingMarkdown.writeAtomically("one\n", to: url)
        try MeetingMarkdown.writeAtomically("two\n", to: url)
        #expect(try String(contentsOf: url, encoding: .utf8) == "two\n")
        let files = try FileManager.default.contentsOfDirectory(
            at: url.deletingLastPathComponent(),
            includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasPrefix("MeetSummaryAtomic-") }
        #expect(files.count == 1)
    }
}
