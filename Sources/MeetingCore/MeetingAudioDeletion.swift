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
        let lease = try MeetingAudioLease(directory: meetingDirectory)
        defer { withExtendedLifetime(lease) {} }
        let current = try MeetingMetadataStore.load(from: meetingDirectory)
        guard current.id == meeting.id else { throw MeetingStoreError.notFound(meeting.id.uuidString) }
        return try deleteLocked(meeting: current)
    }

    static func audioFiles(
        in directory: URL, meeting: MeetingMetadata?, allWAVs: Bool = false
    ) throws -> [URL] {
        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
        )
        return try files.filter { url in
            guard url.pathExtension.lowercased() == "wav" else { return false }
            let name = url.lastPathComponent
            guard allWAVs || TrackKind.allCases.contains(where: { $0.fileName == name.lowercased() })
                || meeting?.tracks.contains(where: { $0.fileName == name }) == true else { return false }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return values.isRegularFile == true && values.isSymbolicLink != true
        }
    }

    static func remove(_ files: [URL]) throws {
        var failure: Error?
        for file in files {
            // unlink cannot recursively remove a directory even if the entry changes.
            if unlink(file.path) != 0, errno != ENOENT, failure == nil {
                failure = MeetingStoreError.writeFailed(
                    "could not delete \(file.lastPathComponent): \(String(cString: strerror(errno)))"
                )
            }
        }
        if let failure { throw failure }
    }

    static func deleteLocked(meeting: MeetingMetadata, files: [URL]? = nil) throws -> Result {
        let directory = meeting.resolvedDirectory()
        let files = try files ?? audioFiles(in: directory, meeting: meeting)
        try remove(files)
        var updated = meeting
        updated.updatedAt = Date()
        updated.audioDeletedAt = meeting.audioDeletedAt ?? updated.updatedAt
        try MeetingMetadataStore.write(updated, to: directory)
        return Result(meeting: updated, deletedFiles: files)
    }
}
