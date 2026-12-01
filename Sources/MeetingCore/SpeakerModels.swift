import Foundation

public struct SpeakerStats: Codable, Sendable, Equatable {
    public var speakerID: String
    public var talkTimeSeconds: Double
    public var turns: Int
    public var wordCount: Int

    public init(
        speakerID: String,
        talkTimeSeconds: Double,
        turns: Int,
        wordCount: Int
    ) {
        self.speakerID = speakerID
        self.talkTimeSeconds = talkTimeSeconds
        self.turns = turns
        self.wordCount = wordCount
    }
}

public struct SpeakerInfo: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var displayName: String
    public var color: String
    public var track: TrackKind?
    public var firstSeen: TimeInterval?

    public init(
        id: String,
        displayName: String,
        color: String,
        track: TrackKind? = nil,
        firstSeen: TimeInterval? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.color = color
        self.track = track
        self.firstSeen = firstSeen
    }
}

public struct SpeakerRegistry: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var meetingID: UUID
    public var speakers: [SpeakerInfo]

    public init(
        schemaVersion: Int = SpeakerRegistry.currentSchemaVersion,
        meetingID: UUID,
        speakers: [SpeakerInfo]
    ) {
        self.schemaVersion = schemaVersion
        self.meetingID = meetingID
        self.speakers = speakers
    }

    public func speaker(_ id: String) -> SpeakerInfo? {
        speakers.first { $0.id == id }
    }
}

public enum SpeakerStoreError: Error, LocalizedError, Sendable {
    case readFailed(String)
    case writeFailed(String)
    case speakerNotFound(String)
    case invalidSchema(Int)

    public var errorDescription: String? {
        switch self {
        case .readFailed(let message):
            return "could not read speakers.json: \(message)"
        case .writeFailed(let message):
            return "could not write speakers.json: \(message)"
        case .speakerNotFound(let id):
            return "speaker not found: \(id)"
        case .invalidSchema(let version):
            return "unsupported speakers.json schema version \(version)"
        }
    }
}

public enum SpeakerStore {
    public static let fileName = "speakers.json"

    private static let palette = [
        "#4C8BF5", "#F28B82", "#34A853", "#FBBC04",
        "#A142F4", "#00ACC1", "#FF7043", "#9E9D24",
    ]

    public static func defaultDisplayName(for id: String) -> String {
        if id == "me" { return "Me" }
        if id == "them" { return "Them" }
        if id.hasPrefix("mic_spk_") {
            let suffix = id.dropFirst("mic_spk_".count)
            if let index = Int(suffix) {
                return "Mic Speaker \(index + 1)"
            }
        }
        if id.hasPrefix("spk_") {
            let suffix = id.dropFirst("spk_".count)
            if let index = Int(suffix) {
                return "Speaker \(index + 1)"
            }
        }
        return id
    }

    public static func color(forIndex index: Int) -> String {
        palette[index % palette.count]
    }

    public static func load(from directory: URL) throws -> SpeakerRegistry {
        do {
            let data = try Data(contentsOf: directory.appendingPathComponent(fileName))
            return try JSONDecoder().decode(SpeakerRegistry.self, from: data)
        } catch {
            throw SpeakerStoreError.readFailed(error.localizedDescription)
        }
    }

    public static func loadIfPresent(from directory: URL) -> SpeakerRegistry? {
        try? load(from: directory)
    }

    public static func write(_ registry: SpeakerRegistry, to directory: URL) throws {
        guard registry.schemaVersion == SpeakerRegistry.currentSchemaVersion else {
            throw SpeakerStoreError.invalidSchema(registry.schemaVersion)
        }
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(registry)
            try data.write(
                to: directory.appendingPathComponent(fileName, isDirectory: false),
                options: .atomic
            )
        } catch let error as SpeakerStoreError {
            throw error
        } catch {
            throw SpeakerStoreError.writeFailed(error.localizedDescription)
        }
    }

    @discardableResult
    public static func rename(
        speakerID: String,
        displayName: String,
        in directory: URL
    ) throws -> SpeakerRegistry {
        var registry = try load(from: directory)
        guard let index = registry.speakers.firstIndex(where: { $0.id == speakerID }) else {
            throw SpeakerStoreError.speakerNotFound(speakerID)
        }
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SpeakerStoreError.writeFailed("display name must not be empty")
        }
        registry.speakers[index].displayName = trimmed
        try write(registry, to: directory)
        return registry
    }

    /// Keep user names/colors for speaker IDs that survive a re-run.
    public static func merged(
        existing: SpeakerRegistry?,
        meetingID: UUID,
        newSpeakers: [SpeakerInfo]
    ) -> SpeakerRegistry {
        let existingByID = Dictionary(
            uniqueKeysWithValues: (existing?.speakers ?? []).map { ($0.id, $0) }
        )
        let merged = newSpeakers.enumerated().map { index, speaker in
            var info = speaker
            if let old = existingByID[speaker.id] {
                info.displayName = old.displayName
                info.color = old.color
            } else if info.color.isEmpty {
                info.color = color(forIndex: index)
            }
            return info
        }
        return SpeakerRegistry(meetingID: meetingID, speakers: merged)
    }
}
