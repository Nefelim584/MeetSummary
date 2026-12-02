import Foundation
import MeetingCore
import Testing

@Suite("Meeting metadata store")
struct MeetingMetadataStoreTests {
    @Test func roundTripsAtomically() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
        let metadata = makeMetadata(id: id, title: "Round trip", directory: directory)

        try MeetingMetadataStore.write(metadata, to: directory)
        #expect(try MeetingMetadataStore.load(from: directory) == metadata)
        #expect(try MeetingMetadataStore.load(id: id, in: root) == metadata)
        #expect(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent(MeetingMetadataStore.fileName).path
        ))
    }

    @Test func overwriteKeepsSingleValidFile() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)

        var metadata = makeMetadata(id: id, title: "First", directory: directory)
        try MeetingMetadataStore.write(metadata, to: directory)
        metadata.title = "Second"
        try MeetingMetadataStore.write(metadata, to: directory)

        #expect(try MeetingMetadataStore.load(from: directory).title == "Second")
    }

    @Test func listsSortedAndSkipsCorruptEntries() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let olderID = UUID()
        let newerID = UUID()
        let olderDirectory = root.appendingPathComponent(olderID.uuidString, isDirectory: true)
        let newerDirectory = root.appendingPathComponent(newerID.uuidString, isDirectory: true)
        var older = makeMetadata(
            id: olderID,
            title: "Older",
            directory: olderDirectory,
            date: Date(timeIntervalSince1970: 1_700_000_000)
        )
        older.durationSeconds = 10
        var newer = makeMetadata(
            id: newerID,
            title: "Newer",
            directory: newerDirectory,
            date: Date(timeIntervalSince1970: 1_700_000_100)
        )
        newer.durationSeconds = 20
        try MeetingMetadataStore.write(older, to: olderDirectory)
        try MeetingMetadataStore.write(newer, to: newerDirectory)

        let corrupt = root.appendingPathComponent("corrupt", isDirectory: true)
        try FileManager.default.createDirectory(at: corrupt, withIntermediateDirectories: true)
        try Data("not json".utf8).write(
            to: corrupt.appendingPathComponent(MeetingMetadataStore.fileName)
        )
        try Data("file".utf8).write(to: root.appendingPathComponent("not-a-directory"))

        let meetings = MeetingMetadataStore.list(in: root)
        #expect(meetings.count == 2)
        #expect(meetings[0].id == newerID)
        #expect(meetings[1].id == olderID)
    }

    @Test func findsUniquePrefix() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(uuidString: "AAAAAAAA-1111-1111-1111-111111111111")!
        let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
        try MeetingMetadataStore.write(
            makeMetadata(id: id, title: "Unique", directory: directory),
            to: directory
        )

        let found = try MeetingMetadataStore.find(prefix: "aaaaaaaa-1111", in: root)
        #expect(found.id == id)
    }

    @Test func rejectsAmbiguousAndMissingPrefixes() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let first = UUID(uuidString: "AAAAAAAA-1111-1111-1111-111111111111")!
        let second = UUID(uuidString: "AAAAAAAA-2222-2222-2222-222222222222")!
        for id in [first, second] {
            let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
            try MeetingMetadataStore.write(
                makeMetadata(id: id, title: id.uuidString, directory: directory),
                to: directory
            )
        }

        do {
            _ = try MeetingMetadataStore.find(prefix: "AAAAAAAA", in: root)
            Issue.record("expected ambiguous prefix error")
        } catch let error as MeetingStoreError {
            if case .ambiguous = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        }

        do {
            _ = try MeetingMetadataStore.find(prefix: "FFFFFFFF", in: root)
            Issue.record("expected missing prefix error")
        } catch let error as MeetingStoreError {
            if case .notFound = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        }
    }

    @Test func deletesAudioFilesAndRecordsMetadata() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
        var metadata = makeMetadata(id: id, title: "Delete audio", directory: directory)
        metadata.tracks.append(
            AudioTrackMetadata(
                kind: .system,
                fileName: "system.wav",
                sampleRate: 48_000,
                channelCount: 2,
                durationSeconds: 0,
                firstHostTime: 1_000,
                startOffsetSeconds: 0
            )
        )
        try MeetingMetadataStore.write(metadata, to: directory)
        try Data([0, 1, 2]).write(to: directory.appendingPathComponent("mic.wav"))
        try Data([3, 4, 5]).write(to: directory.appendingPathComponent("system.wav"))
        try Data("keep".utf8).write(to: directory.appendingPathComponent("transcript.json"))

        let result = try MeetingAudioDeletion.deleteAudio(meeting: metadata)
        #expect(result.deletedFiles.count == 2)
        #expect(!FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("mic.wav").path
        ))
        #expect(!FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("system.wav").path
        ))
        #expect(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("transcript.json").path
        ))
        #expect(result.meeting.audioDeletedAt != nil)
        #expect(result.meeting.audioDeleted)

        let loaded = try MeetingMetadataStore.load(from: directory)
        #expect(loaded.audioDeletedAt != nil)
        #expect(loaded.tracks.count == 2)
    }

    private func makeMetadata(
        id: UUID,
        title: String,
        directory: URL,
        date: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> MeetingMetadata {
        MeetingMetadata(
            id: id,
            title: title,
            createdAt: date,
            updatedAt: date,
            macOSVersion: "26.7.3",
            status: .finished,
            durationSeconds: 0,
            directory: directory.path,
            tracks: [
                AudioTrackMetadata(
                    kind: .mic,
                    fileName: "mic.wav",
                    sampleRate: 48_000,
                    channelCount: 1,
                    durationSeconds: 0,
                    firstHostTime: 1_000,
                    startOffsetSeconds: 0
                ),
            ]
        )
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryMetadataTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
