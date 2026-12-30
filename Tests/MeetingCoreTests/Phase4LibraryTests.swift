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
        let storage = try StorageUsage.report(
            library: fixture.library,
            recordingsDirectory: fixture.paths.recordings
        )
        #expect(storage.audioBytes == 0)

        let reloadedMetadata = try MeetingMetadataStore.load(
            id: fixture.meeting.id,
            in: fixture.paths.recordings
        )
        #expect(reloadedMetadata.audioDeleted)
        #expect(reloadedMetadata.audioDeletedAt != nil)
        let afterExport = try #require(try fixture.library.meeting(id: fixture.meeting.id))
        #expect(afterExport.processingStatus == "exported")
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

    @Test func relocatedRecordingsRebaseMetadataLibraryAndExport() throws {
        let fixture = try Phase4Fixture()
        defer { fixture.cleanup() }

        // Move the entire Recordings folder to a brand-new path while meeting.json and
        // library.sqlite still contain the original absolute paths.
        let relocatedRecordings = fixture.root.appendingPathComponent("RelocatedRecs", isDirectory: true)
        try FileManager.default.moveItem(at: fixture.paths.recordings, to: relocatedRecordings)

        let loaded = try MeetingMetadataStore.load(id: fixture.meeting.id, in: relocatedRecordings)
        let expectedDir = relocatedRecordings
            .appendingPathComponent(fixture.meeting.id.uuidString, isDirectory: true)
            .standardizedFileURL.path
        #expect(loaded.directory == expectedDir)

        let syncReport = try fixture.library.syncFromDiskReportingStats(
            recordingsDirectory: relocatedRecordings
        )
        #expect(syncReport.updated == 1)
        #expect(syncReport.pruned == 0)

        let record = try #require(try fixture.library.meeting(id: fixture.meeting.id))
        #expect(record.directory == expectedDir)
        #expect(record.transcriptPath == expectedDir + "/transcript.json")

        let exported = try MeetingExportService.export(
            meeting: loaded,
            library: fixture.library,
            options: MeetingExportOptions(vaultDirectory: fixture.paths.vault)
        )
        #expect(exported.notesURL.path == expectedDir + "/notes.md")
        #expect(FileManager.default.fileExists(atPath: exported.exportURL.path))
    }

    @Test func findPrefixEscapesSQLWildcards() throws {
        let fixture = try Phase4Fixture()
        defer { fixture.cleanup() }

        for wildcard in ["%", "_", "33%", "33_"] {
            do {
                _ = try fixture.library.find(prefix: wildcard)
                Issue.record("expected notFound for wildcard prefix '\(wildcard)'")
            } catch let error as MeetingStoreError {
                if case .notFound = error {
                    // expected
                } else {
                    Issue.record("unexpected error for '\(wildcard)': \(error)")
                }
            }
        }
    }

    @Test func batchedMeetingsParityAndHighBitHostTime() throws {
        let fixture = try Phase4Fixture()
        defer { fixture.cleanup() }

        let highBitHostTime: UInt64 = (UInt64(1) << 63) | 0x1234_5678
        var secondIDs: [UUID] = []
        for idx in 1...3 {
            let id = UUID()
            secondIDs.append(id)
            let dir = fixture.paths.meetingDirectory(for: id)
            let meta = MeetingMetadata(
                id: id,
                title: "Batched \(idx)",
                createdAt: Phase4Fixture.createdAt.addingTimeInterval(Double(idx * 60)),
                updatedAt: Phase4Fixture.createdAt.addingTimeInterval(Double(idx * 60 + 10)),
                macOSVersion: "26.0",
                status: .finished,
                durationSeconds: 120,
                directory: dir.path,
                tracks: [
                    AudioTrackMetadata(
                        kind: .mic,
                        fileName: "mic.wav",
                        sampleRate: 48_000,
                        channelCount: 1,
                        durationSeconds: 120,
                        firstHostTime: idx == 1 ? highBitHostTime : UInt64(idx * 100),
                        startOffsetSeconds: 0
                    ),
                ]
            )
            try MeetingMetadataStore.write(meta, to: dir)
        }

        try fixture.library.syncFromDisk(recordingsDirectory: fixture.paths.recordings)

        let all = try fixture.library.meetings()
        #expect(all.count == 4)
        for item in all {
            let single = try #require(try fixture.library.meeting(id: item.id))
            #expect(item == single)
        }

        let limited = try fixture.library.meetings(limit: 2)
        #expect(limited.count == 2)
        #expect(limited.map(\.id) == Array(all.prefix(2).map(\.id)))

        let highBitMeeting = try #require(try fixture.library.meeting(id: secondIDs[0]))
        #expect(highBitMeeting.tracks.first?.firstHostTime == highBitHostTime)
    }

    @Test func incrementalSyncSkipsUnchangedAndPrunesDeletedDirectories() throws {
        let fixture = try Phase4Fixture()
        defer { fixture.cleanup() }

        // Already synced during fixture init; second sync should skip without decoding.
        let second = try fixture.library.syncFromDiskReportingStats(
            recordingsDirectory: fixture.paths.recordings
        )
        #expect(second == LibrarySyncReport(updated: 0, skipped: 1, pruned: 0))

        // Modify meeting.json on disk -> detected and updated.
        var modified = fixture.meeting
        modified.title = "Updated Title"
        try MeetingMetadataStore.write(modified, to: fixture.meetingDirectory)
        let afterEdit = try fixture.library.syncFromDiskReportingStats(
            recordingsDirectory: fixture.paths.recordings
        )
        #expect(afterEdit == LibrarySyncReport(updated: 1, skipped: 0, pruned: 0))
        #expect(try fixture.library.meeting(id: fixture.meeting.id)?.title == "Updated Title")

        // Delete recording directory on disk -> pruned from library on next sync.
        try FileManager.default.removeItem(at: fixture.meetingDirectory)
        let afterDelete = try fixture.library.syncFromDiskReportingStats(
            recordingsDirectory: fixture.paths.recordings
        )
        #expect(afterDelete == LibrarySyncReport(updated: 0, skipped: 0, pruned: 1))
        #expect(try fixture.library.meetings().isEmpty)
    }

    @Test func processingStatusDistinguishesSummarizedFromExported() throws {
        let fixture = try Phase4Fixture()
        defer { fixture.cleanup() }

        let summary = MeetingSummary(
            meetingID: fixture.meeting.id,
            meetingTitle: fixture.meeting.title,
            generatedAt: Phase4Fixture.generatedAt,
            model: "qwen3.5-4b",
            promptVersion: "v1",
            summary: "Discussed Q1 roadmap.",
            decisions: ["Ship Phase 6"],
            actionItems: [],
            openQuestions: []
        )
        try SummaryStore.write(summary, to: fixture.meetingDirectory)

        // Writing local notes.md alone must keep status as "summarized", not "exported".
        _ = try MeetingExportService.writeNotes(
            meeting: fixture.meeting,
            library: fixture.library
        )
        let summarized = try #require(try fixture.library.meeting(id: fixture.meeting.id))
        #expect(summarized.notesPath != nil)
        #expect(summarized.processingStatus == "summarized")
        #expect(summarized.artifact(.export) == nil)

        // After an actual vault export, status becomes "exported" and survives refresh/sync.
        _ = try MeetingExportService.export(
            meeting: fixture.meeting,
            library: fixture.library,
            options: MeetingExportOptions(vaultDirectory: fixture.paths.vault)
        )
        let exported = try #require(try fixture.library.meeting(id: fixture.meeting.id))
        #expect(exported.processingStatus == "exported")

        try fixture.library.refresh(meeting: fixture.meeting)
        let afterRefresh = try #require(try fixture.library.meeting(id: fixture.meeting.id))
        #expect(afterRefresh.processingStatus == "exported")
    }

    @Test func migrationV2DropsRedundantAndUnusedIndexes() throws {
        let fixture = try Phase4Fixture()
        defer { fixture.cleanup() }

        let result = ProcessRunner.runSync(
            executable: URL(fileURLWithPath: "/usr/bin/sqlite3"),
            arguments: [
                fixture.paths.libraryDatabase.path,
                "SELECT name FROM sqlite_master WHERE type = 'index';",
            ],
            timeout: 10
        )
        #expect(result.succeeded)
        let indexes = Set(result.stdout.split(whereSeparator: \.isNewline).map(String.init))
        #expect(!indexes.contains("idx_artifacts_meeting_kind"))
        #expect(!indexes.contains("idx_meetings_transcript"))
        #expect(!indexes.contains("idx_meetings_summary"))
        #expect(indexes.contains("idx_meetings_created_at"))
    }
}
