import Foundation

public enum MeetingAudioDeletion {
    public struct Result: Sendable {
        public var meeting: MeetingMetadata
        public var deletedFiles: [URL]

        public init(meeting: MeetingMetadata, deletedFiles: [URL]) {
            self.meeting = meeting
            self.deletedFiles = deletedFiles
        }
    }

    /// Deletes every track file for the meeting, then records the deletion in
    /// meeting.json. The transcript, speakers, summary, and notes are untouched.
    @discardableResult
    public static func deleteAudio(
        meeting: MeetingMetadata,
        directory: URL? = nil
    ) throws -> Result {
        let meetingDirectory = directory
            ?? URL(fileURLWithPath: meeting.directory, isDirectory: true)
        var deleted: [URL] = []

        for track in meeting.tracks {
            let url = meetingDirectory.appendingPathComponent(track.fileName, isDirectory: false)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            do {
                try FileManager.default.removeItem(at: url)
                deleted.append(url)
            } catch {
                throw MeetingStoreError.writeFailed(
                    "could not delete \(track.fileName): \(error.localizedDescription)"
                )
            }
        }

        var updated = meeting
        updated.directory = meetingDirectory.standardizedFileURL.path
        updated.updatedAt = Date()
        updated.audioDeletedAt = Date()
        try MeetingMetadataStore.write(updated, to: meetingDirectory)
        return Result(meeting: updated, deletedFiles: deleted)
    }
}
