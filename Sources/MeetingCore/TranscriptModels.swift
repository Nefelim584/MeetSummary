import Foundation

public enum TranscriptWarningKind: String, Codable, Sendable {
    case lowConfidence
    case noSpeech
    case clippedAudio
    case emptyTranscript
    case missingTimestamps
    case chunkFailed
    case duplicateBoundary
    case suspectedHallucination
    case languageUnknown
    case speakerOverlap
    case speakerUncertain
    case echoSuspected
}

public struct TranscriptWarning: Codable, Sendable, Equatable {
    public var kind: TranscriptWarningKind
    public var message: String
    public var segmentID: String?

    public init(kind: TranscriptWarningKind, message: String, segmentID: String? = nil) {
        self.kind = kind
        self.message = message
        self.segmentID = segmentID
    }
}

public struct TranscriptWord: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var text: String
    public var startTime: TimeInterval
    public var endTime: TimeInterval
    public var confidence: Float
    public var speaker: String?
    public var speakerConfidence: Float?
    public var overlapRatio: Float?

    public init(
        id: String,
        text: String,
        startTime: TimeInterval,
        endTime: TimeInterval,
        confidence: Float,
        speaker: String? = nil,
        speakerConfidence: Float? = nil,
        overlapRatio: Float? = nil
    ) {
        self.id = id
        self.text = text
        self.startTime = startTime
        self.endTime = endTime
        self.confidence = confidence
        self.speaker = speaker
        self.speakerConfidence = speakerConfidence
        self.overlapRatio = overlapRatio
    }
}

public struct TranscriptSegment: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var startTime: TimeInterval
    public var endTime: TimeInterval
    public var text: String
    public var confidence: Float
    public var words: [TranscriptWord]
    public var warnings: [TranscriptWarning]
    public var speaker: String?
    public var speakerConfidence: Float?
    public var overlapRatio: Float?

    public init(
        id: String,
        startTime: TimeInterval,
        endTime: TimeInterval,
        text: String,
        confidence: Float,
        words: [TranscriptWord],
        warnings: [TranscriptWarning],
        speaker: String? = nil,
        speakerConfidence: Float? = nil,
        overlapRatio: Float? = nil
    ) {
        self.id = id
        self.startTime = startTime
        self.endTime = endTime
        self.text = text
        self.confidence = confidence
        self.words = words
        self.warnings = warnings
        self.speaker = speaker
        self.speakerConfidence = speakerConfidence
        self.overlapRatio = overlapRatio
    }
}

public struct ASRMetadata: Codable, Sendable, Equatable {
    public var engine: String
    public var modelVersion: String
    public var modelPath: String
    public var sampleRate: Int
    public var language: String?
    public var languageSource: String?
    public var chunkCount: Int

    public init(
        engine: String,
        modelVersion: String,
        modelPath: String,
        sampleRate: Int,
        language: String?,
        languageSource: String?,
        chunkCount: Int
    ) {
        self.engine = engine
        self.modelVersion = modelVersion
        self.modelPath = modelPath
        self.sampleRate = sampleRate
        self.language = language
        self.languageSource = languageSource
        self.chunkCount = chunkCount
    }
}

public struct TrackTranscript: Codable, Sendable, Equatable {
    public var kind: TrackKind
    public var startOffsetSeconds: Double
    public var durationSeconds: Double
    public var language: String?
    public var segments: [TranscriptSegment]
    public var warnings: [TranscriptWarning]
    public var cached: Bool
    public var metadata: ASRMetadata
    // Reuse the meeting's own raw ASR result, never a second copy of its text.
    var asrCacheKey: String?

    public init(
        kind: TrackKind,
        startOffsetSeconds: Double,
        durationSeconds: Double,
        language: String?,
        segments: [TranscriptSegment],
        warnings: [TranscriptWarning],
        cached: Bool,
        metadata: ASRMetadata
    ) {
        self.kind = kind
        self.startOffsetSeconds = startOffsetSeconds
        self.durationSeconds = durationSeconds
        self.language = language
        self.segments = segments
        self.warnings = warnings
        self.cached = cached
        self.metadata = metadata
    }
}

public struct TranscriptMetrics: Codable, Sendable, Equatable {
    public var modelLoadSeconds: Double
    public var audioDurationSeconds: Double
    public var processingSeconds: Double
    public var wallTimeSeconds: Double
    public var realTimeFactor: Double
    public var peakMemoryBytes: UInt64?
    public var cacheHits: Int
    public var cacheMisses: Int

    public init(
        modelLoadSeconds: Double,
        audioDurationSeconds: Double,
        processingSeconds: Double,
        wallTimeSeconds: Double,
        realTimeFactor: Double,
        peakMemoryBytes: UInt64?,
        cacheHits: Int,
        cacheMisses: Int
    ) {
        self.modelLoadSeconds = modelLoadSeconds
        self.audioDurationSeconds = audioDurationSeconds
        self.processingSeconds = processingSeconds
        self.wallTimeSeconds = wallTimeSeconds
        self.realTimeFactor = realTimeFactor
        self.peakMemoryBytes = peakMemoryBytes
        self.cacheHits = cacheHits
        self.cacheMisses = cacheMisses
    }
}

public struct Transcript: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public var meetingID: UUID
    public var meetingTitle: String
    public var generatedAt: Date
    public var tracks: [TrackTranscript]
    public var metrics: TranscriptMetrics
    public var warnings: [TranscriptWarning]
    public var speakerStats: [SpeakerStats]?

    public init(
        schemaVersion: Int = Transcript.currentSchemaVersion,
        meetingID: UUID,
        meetingTitle: String,
        generatedAt: Date,
        tracks: [TrackTranscript],
        metrics: TranscriptMetrics,
        warnings: [TranscriptWarning] = [],
        speakerStats: [SpeakerStats]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.meetingID = meetingID
        self.meetingTitle = meetingTitle
        self.generatedAt = generatedAt
        self.tracks = tracks
        self.metrics = metrics
        self.warnings = warnings
        self.speakerStats = speakerStats
    }

    public func track(_ kind: TrackKind) -> TrackTranscript? {
        tracks.first { $0.kind == kind }
    }
}

public enum TranscriptStoreError: Error, LocalizedError, Sendable {
    case readFailed(String)
    case writeFailed(String)
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .readFailed(let message):
            return "could not read transcript: \(message)"
        case .writeFailed(let message):
            return "could not write transcript: \(message)"
        case .invalid(let message):
            return "invalid transcript: \(message)"
        }
    }
}

public enum TranscriptStore {
    public static let fileName = "transcript.json"

    public static func encode(_ transcript: Transcript) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            return try encoder.encode(transcript)
        } catch {
            throw TranscriptStoreError.writeFailed(error.localizedDescription)
        }
    }

    public static func write(_ transcript: Transcript, to directory: URL) throws {
        try validate(transcript)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try encode(transcript)
            try data.write(
                to: directory.appendingPathComponent(fileName, isDirectory: false),
                options: .atomic
            )
        } catch let error as TranscriptStoreError {
            throw error
        } catch {
            throw TranscriptStoreError.writeFailed(error.localizedDescription)
        }

        // Re-read and validate the file that actually hit disk.
        try validate(try load(from: directory))
    }

    public static func load(from directory: URL) throws -> Transcript {
        do {
            let data = try Data(contentsOf: directory.appendingPathComponent(fileName))
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(Transcript.self, from: data)
        } catch let error as TranscriptStoreError {
            throw error
        } catch {
            throw TranscriptStoreError.readFailed(error.localizedDescription)
        }
    }

    public static func validate(_ transcript: Transcript) throws {
        guard transcript.schemaVersion == Transcript.currentSchemaVersion else {
            throw TranscriptStoreError.invalid(
                "unsupported schema version \(transcript.schemaVersion)"
            )
        }

        let kinds = transcript.tracks.map(\.kind)
        guard Set(kinds).count == kinds.count else {
            throw TranscriptStoreError.invalid("duplicate track kinds")
        }

        for track in transcript.tracks {
            guard track.startOffsetSeconds >= 0, track.durationSeconds >= 0 else {
                throw TranscriptStoreError.invalid("negative track timing")
            }
            for segment in track.segments {
                guard segment.startTime >= 0, segment.endTime >= segment.startTime else {
                    throw TranscriptStoreError.invalid("invalid segment timing \(segment.id)")
                }
                for word in segment.words {
                    guard word.startTime >= 0, word.endTime >= word.startTime else {
                        throw TranscriptStoreError.invalid("invalid word timing \(word.id)")
                    }
                    guard
                        word.startTime >= segment.startTime - 0.05,
                        word.endTime <= segment.endTime + 0.05
                    else {
                        throw TranscriptStoreError.invalid(
                            "word \(word.id) lies outside segment \(segment.id)"
                        )
                    }
                }
            }
        }
    }
}
