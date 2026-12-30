import Foundation

public enum TrackKind: String, Codable, Sendable, CaseIterable {
    case mic
    case system

    public var fileName: String {
        switch self {
        case .mic: return "mic.wav"
        case .system: return "system.wav"
        }
    }

    public var displayName: String {
        switch self {
        case .mic: return "Microphone"
        case .system: return "System audio"
        }
    }
}

public enum MeetingStatus: String, Codable, Sendable {
    case recording
    case finished
    case failed
    case cancelled
}

public struct AudioTrackMetadata: Codable, Sendable, Equatable {
    public var kind: TrackKind
    public var fileName: String
    public var sampleRate: Double
    public var channelCount: Int
    public var durationSeconds: Double
    public var firstHostTime: UInt64?
    public var startOffsetSeconds: Double

    public init(
        kind: TrackKind,
        fileName: String,
        sampleRate: Double,
        channelCount: Int,
        durationSeconds: Double,
        firstHostTime: UInt64?,
        startOffsetSeconds: Double
    ) {
        self.kind = kind
        self.fileName = fileName
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.durationSeconds = durationSeconds
        self.firstHostTime = firstHostTime
        self.startOffsetSeconds = startOffsetSeconds
    }
}

public struct MeetingMetadata: Codable, Sendable, Equatable, Identifiable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var id: UUID
    public var title: String
    public var createdAt: Date
    public var updatedAt: Date
    public var appVersion: String
    public var macOSVersion: String
    public var status: MeetingStatus
    public var durationSeconds: Double
    public var directory: String
    public var tracks: [AudioTrackMetadata]
    public var error: String?
    public var audioDeletedAt: Date?
    /// Absent on legacy recordings, which must not be silently swept on upgrade.
    public var audioRetention: AudioRetentionPolicy?

    public var availableAudioTracks: Set<TrackKind> {
        guard !audioDeleted else { return [] }
        let directory = resolvedDirectory()
        return Set(tracks.compactMap { track in
            let url = directory.appendingPathComponent(track.fileName)
            return FileManager.default.fileExists(atPath: url.path) ? track.kind : nil
        })
    }

    public init(
        schemaVersion: Int = MeetingMetadata.currentSchemaVersion,
        id: UUID,
        title: String,
        createdAt: Date,
        updatedAt: Date,
        appVersion: String = AppInfo.version,
        macOSVersion: String,
        status: MeetingStatus,
        durationSeconds: Double,
        directory: String,
        tracks: [AudioTrackMetadata],
        error: String? = nil,
        audioDeletedAt: Date? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.appVersion = appVersion
        self.macOSVersion = macOSVersion
        self.status = status
        self.durationSeconds = durationSeconds
        self.directory = directory
        self.tracks = tracks
        self.error = error
        self.audioDeletedAt = audioDeletedAt
    }

    public var audioDeleted: Bool {
        audioDeletedAt != nil
    }

    public func track(_ kind: TrackKind) -> AudioTrackMetadata? {
        tracks.first { $0.kind == kind }
    }

    public func resolvedDirectory(in recordingsDirectory: URL? = nil) -> URL {
        if let recordingsDirectory {
            return recordingsDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        }
        return URL(fileURLWithPath: directory, isDirectory: true)
    }
}

public enum MeetingStoreError: Error, LocalizedError, Sendable {
    case notFound(String)
    case ambiguous(String, Int)
    case writeFailed(String)
    case readFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let id):
            return "meeting not found: \(id)"
        case .ambiguous(let id, let count):
            return "meeting id prefix '\(id)' matches \(count) meetings"
        case .writeFailed(let message):
            return "could not write meeting metadata: \(message)"
        case .readFailed(let message):
            return "could not read meeting metadata: \(message)"
        }
    }
}

public enum MeetingMetadataStore {
    public static let fileName = "meeting.json"

    public static func write(_ metadata: MeetingMetadata, to directory: URL) throws {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(metadata)
            try data.write(
                to: directory.appendingPathComponent(fileName, isDirectory: false),
                options: .atomic
            )
        } catch {
            throw MeetingStoreError.writeFailed(error.localizedDescription)
        }
    }

    public static func load(from directory: URL) throws -> MeetingMetadata {
        do {
            let data = try Data(contentsOf: directory.appendingPathComponent(fileName))
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            var metadata = try decoder.decode(MeetingMetadata.self, from: data)
            // Always rebase `directory` to the folder we actually loaded from so relocated
            // recordings and restored backups never point to stale absolute paths.
            metadata.directory = directory.standardizedFileURL.path
            return metadata
        } catch {
            throw MeetingStoreError.readFailed(error.localizedDescription)
        }
    }

    public static func load(id: UUID, in recordingsDirectory: URL) throws -> MeetingMetadata {
        try load(from: recordingsDirectory.appendingPathComponent(id.uuidString, isDirectory: true))
    }

    public static func list(in recordingsDirectory: URL) -> [MeetingMetadata] {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(
            at: recordingsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return entries.compactMap { url in
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            guard isDirectory else { return nil }
            return try? load(from: url)
        }.sorted { $0.createdAt > $1.createdAt }
    }

    public static func find(prefix: String, in recordingsDirectory: URL) throws -> MeetingMetadata {
        let normalized = prefix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else {
            throw MeetingStoreError.notFound(prefix)
        }
        let matches = list(in: recordingsDirectory).filter {
            $0.id.uuidString.lowercased().hasPrefix(normalized)
        }
        switch matches.count {
        case 1:
            return matches[0]
        case 0:
            throw MeetingStoreError.notFound(prefix)
        default:
            throw MeetingStoreError.ambiguous(prefix, matches.count)
        }
    }
}
