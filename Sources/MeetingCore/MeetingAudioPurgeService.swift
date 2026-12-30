import Darwin
import Foundation

public enum AudioRetentionPolicy: Codable, Hashable, Sendable {
    case ephemeral
    case ttl(hours: Int)
    case keep

    public var validated: Self {
        if case .ttl(let hours) = self, hours <= 0 { return .ephemeral }
        return self
    }

    fileprivate var lifetime: TimeInterval? {
        switch validated {
        case .ephemeral: return 24 * 3600 // Recovery window for unfinished work.
        case .ttl(let hours): return TimeInterval(hours) * 3600
        case .keep: return nil
        }
    }
}

/// The directory inode survives atomic replacements of meeting.json. The OS releases
/// this non-blocking lock even on a crash, so abandoned captures can be swept later.
public final class MeetingAudioLease: Sendable {
    private let descriptor: Int32
    private let directory: URL

    public init(directory: URL) throws {
        self.directory = directory
        descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_EXLOCK | O_NONBLOCK)
        guard descriptor >= 0 else {
            if errno == EWOULDBLOCK { throw POSIXError(.EAGAIN) }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    public func loadForProcessing(override: AudioRetentionPolicy? = nil,
                                  fallback: AudioRetentionPolicy = .ephemeral) throws -> MeetingMetadata {
        var meeting = try MeetingMetadataStore.load(from: directory)
        if let override, !meeting.audioDeleted {
            meeting.audioRetention = override.validated
            try MeetingMetadataStore.write(meeting, to: directory)
        } else if meeting.audioRetention == nil {
            meeting.audioRetention = fallback.validated
        }
        return meeting
    }

    /// Call only after all requested audio stages have persisted their outputs.
    public func finishProcessing(_ meeting: MeetingMetadata) throws -> MeetingAudioDeletion.Result {
        guard meeting.directory == directory.standardizedFileURL.path else {
            throw MeetingStoreError.writeFailed("meeting directory changed during processing")
        }
        guard meeting.audioRetention == .ephemeral, !meeting.audioDeleted else {
            return .init(meeting: meeting, deletedFiles: [])
        }
        return try MeetingAudioDeletion.deleteLocked(meeting: meeting)
    }

    deinit { close(descriptor) }
}

public enum MeetingAudioPurgeService {
    public enum Scope: Sendable {
        case expired
        case all
        case meeting(UUID)
    }

    public struct Result: Sendable {
        public internal(set) var deletedFiles = 0
        public internal(set) var busyMeetings = 0
    }

    public static func purge(paths: Paths, library: MeetingLibrary, scope: Scope = .expired,
                             now: Date = Date()) throws -> Result {
        var result = Result()
        let fm = FileManager.default
        var firstFailure: Error?
        do {
            try TranscriptionService.removeLegacyCache(appSupport: paths.appSupport)
        } catch {
            firstFailure = error
        }
        guard fm.fileExists(atPath: paths.recordings.path) else {
            if let firstFailure { throw firstFailure }
            return result
        }
        let directories: [URL]
        if case .meeting(let id) = scope {
            directories = [paths.recordings.appendingPathComponent(id.uuidString, isDirectory: true)]
        } else {
            directories = try fm.contentsOfDirectory(at: paths.recordings,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
        }
        for directory in directories {
            guard let id = UUID(uuidString: directory.lastPathComponent) else { continue }
            do {
                let info = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard info.isDirectory == true, info.isSymbolicLink != true else { continue }
                let lease = try MeetingAudioLease(directory: directory)
                defer { withExtendedLifetime(lease) {} }
                let metadataURL = directory.appendingPathComponent(MeetingMetadataStore.fileName)
                let meeting: MeetingMetadata?
                if fm.fileExists(atPath: metadataURL.path) {
                    meeting = try MeetingMetadataStore.load(from: directory)
                    guard meeting?.id == id else { continue }
                } else {
                    meeting = nil
                }
                // Do not infer consent to erase historical meetings on upgrade.
                if case .expired = scope, let meeting, meeting.audioRetention == nil { continue }
                // Only an explicit all-audio purge may remove unlisted WAVs, and only
                // within a verified meeting folder. Orphans use canonical names only.
                let allWAVs = if case .all = scope { meeting != nil } else { false }
                let files = try MeetingAudioDeletion.audioFiles(
                    in: directory, meeting: meeting, allWAVs: allWAVs
                )
                guard !files.isEmpty else { continue }
                if case .expired = scope, meeting?.status != .cancelled {
                    guard let lifetime = (meeting?.audioRetention ?? .ephemeral).lifetime else { continue }
                    var lastWrite = Date.distantPast
                    for file in files {
                        let values = try file.resourceValues(forKeys: [.contentModificationDateKey])
                        lastWrite = max(lastWrite, values.contentModificationDate ?? now)
                    }
                    guard now.timeIntervalSince(lastWrite) >= lifetime else { continue }
                }
                if var meeting {
                    if meeting.status == .recording { meeting.status = .failed }
                    let deletion = try MeetingAudioDeletion.deleteLocked(meeting: meeting, files: files)
                    result.deletedFiles += deletion.deletedFiles.count
                    try library.refresh(meeting: deletion.meeting)
                } else {
                    // A UUID directory without metadata can only be attributed to capture
                    // by the two canonical filenames. Never invent a library record for it.
                    try MeetingAudioDeletion.remove(files)
                    result.deletedFiles += files.count
                }
            } catch let error as POSIXError where error.code == .EAGAIN {
                result.busyMeetings += 1
            } catch {
                if firstFailure == nil { firstFailure = error }
            }
        }
        if let firstFailure { throw firstFailure }
        return result
    }
}
