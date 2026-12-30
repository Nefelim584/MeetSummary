import Foundation
import MeetingCore
import Testing

@Suite("Meeting audio purge")
struct MeetingAudioPurgeTests {
    @Test(arguments: [AudioRetentionPolicy.ephemeral, .ttl(hours: 48)])
    func expiryUsesLastTrackWriteAndRefreshesLibrary(_ policy: AudioRetentionPolicy) throws {
        let fixture = try Phase4Fixture()
        defer { fixture.cleanup() }
        var meeting = fixture.meeting
        meeting.audioRetention = policy
        meeting.status = .recording // Abandoned capture: no process holds the lease.
        try MeetingMetadataStore.write(meeting, to: fixture.meetingDirectory)
        let lastWrite = Phase4Fixture.generatedAt
        let lifetime: TimeInterval = policy == .ephemeral ? 24 * 3600 : 48 * 3600
        for track in meeting.tracks {
            let date = track.kind == .mic ? lastWrite.addingTimeInterval(-3600) : lastWrite
            try FileManager.default.setAttributes(
                [.modificationDate: date],
                ofItemAtPath: fixture.meetingDirectory.appendingPathComponent(track.fileName).path
            )
        }
        func sweep(offset: TimeInterval) throws -> Int {
            try MeetingAudioPurgeService.purge(
                paths: fixture.paths, library: fixture.library,
                now: lastWrite.addingTimeInterval(lifetime + offset)
            ).deletedFiles
        }
        #expect(try sweep(offset: -1) == 0)
        #expect(meeting.availableAudioTracks == [.mic, .system])
        #expect(try sweep(offset: 0) == 2)
        #expect(meeting.availableAudioTracks.isEmpty)
        let saved = try MeetingMetadataStore.load(from: fixture.meetingDirectory)
        #expect(saved.audioDeletedAt != nil)
        let indexed = try #require(try fixture.library.meeting(id: meeting.id))
        #expect(indexed.status == .failed)
        #expect(try TranscriptStore.load(from: fixture.meetingDirectory) == fixture.transcript)
        #expect(try sweep(offset: 1) == 0)
    }

    @Test func orphanSweepOnlyTouchesCaptureFilesInsideRealUUIDFolders() throws {
        let fixture = try Phase4Fixture()
        defer { fixture.cleanup() }
        let fm = FileManager.default
        let orphan = fixture.paths.meetingDirectory(for: UUID())
        try fm.createDirectory(at: orphan, withIntermediateDirectories: true)
        let capture = orphan.appendingPathComponent("mic.wav")
        let unrelated = orphan.appendingPathComponent("music.wav")
        let outside = fixture.root.appendingPathComponent("system.wav")
        for url in [capture, unrelated, outside] {
            try Data("synthetic".utf8).write(to: url)
            try fm.setAttributes([.modificationDate: Phase4Fixture.createdAt], ofItemAtPath: url.path)
        }
        try fm.createSymbolicLink(at: orphan.appendingPathComponent("system.wav"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: fixture.paths.meetingDirectory(for: UUID()), withDestinationURL: fixture.root)
        let result = try MeetingAudioPurgeService.purge(
            paths: fixture.paths, library: fixture.library,
            now: Phase4Fixture.createdAt.addingTimeInterval(25 * 3600)
        )
        #expect(result.deletedFiles == 1)
        #expect(!fm.fileExists(atPath: capture.path))
        #expect(fm.fileExists(atPath: unrelated.path))
        #expect(fm.fileExists(atPath: outside.path))
        #expect(!fm.fileExists(atPath: orphan.appendingPathComponent("meeting.json").path))
    }

    @Test func automaticCleanupProtectsLegacyAndKeptRecordings() throws {
        let fixture = try Phase4Fixture()
        defer { fixture.cleanup() }
        var meeting = fixture.meeting
        for policy in [nil, AudioRetentionPolicy.keep] {
            meeting.audioRetention = policy
            try MeetingMetadataStore.write(meeting, to: fixture.meetingDirectory)
            _ = try MeetingAudioPurgeService.purge(
                paths: fixture.paths, library: fixture.library, now: .distantFuture
            )
            #expect(meeting.availableAudioTracks == [.mic, .system])
        }
        let result = try MeetingAudioPurgeService.purge(
            paths: fixture.paths, library: fixture.library, scope: .meeting(meeting.id)
        )
        #expect(result.deletedFiles == 2)
        #expect(meeting.availableAudioTracks.isEmpty)
        #expect(try TranscriptStore.load(from: fixture.meetingDirectory) == fixture.transcript)
    }
}
