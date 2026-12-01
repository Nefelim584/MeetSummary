import Foundation

public struct DiarizationEngineDescriptor: Sendable, Equatable {
    public var engine: String
    public var modelVersion: String
    public var modelPath: String
    public var sampleRate: Int

    public init(engine: String, modelVersion: String, modelPath: String, sampleRate: Int) {
        self.engine = engine
        self.modelVersion = modelVersion
        self.modelPath = modelPath
        self.sampleRate = sampleRate
    }
}

public struct DiarizationTurn: Sendable, Equatable {
    public var speakerID: String
    public var startTime: TimeInterval
    public var endTime: TimeInterval
    public var confidence: Float

    public init(
        speakerID: String,
        startTime: TimeInterval,
        endTime: TimeInterval,
        confidence: Float
    ) {
        self.speakerID = speakerID
        self.startTime = startTime
        self.endTime = endTime
        self.confidence = confidence
    }
}

public struct DiarizationOutput: Sendable, Equatable {
    public var turns: [DiarizationTurn]
    public var speakerCount: Int
    public var processingTime: TimeInterval

    public init(turns: [DiarizationTurn], speakerCount: Int, processingTime: TimeInterval) {
        self.turns = turns
        self.speakerCount = speakerCount
        self.processingTime = processingTime
    }
}

public enum DiarizationEngineError: Error, LocalizedError, Sendable {
    case notLoaded
    case loadFailed(String)
    case processingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notLoaded:
            return "Diarization models are not loaded."
        case .loadFailed(let message):
            return "Could not load diarization models: \(message)"
        case .processingFailed(let message):
            return "Diarization failed: \(message)"
        }
    }
}

public protocol DiarizationEngine: Sendable {
    nonisolated var descriptor: DiarizationEngineDescriptor { get }
    func loadModels(progress: @escaping @Sendable (String) -> Void) async throws
    func diarize(samples: [Float]) async throws -> DiarizationOutput
    func unload() async
}


/// Clamp model output to the recorded track before it reaches the transcript.
enum DiarizationTurnNormalizer {
    static func normalize(
        _ turns: [DiarizationTurn],
        duration: TimeInterval
    ) -> [DiarizationTurn] {
        guard duration.isFinite, duration > 0 else { return [] }
        return turns.compactMap { turn in
            guard turn.startTime.isFinite, turn.endTime.isFinite else { return nil }
            let start = max(0, turn.startTime)
            let end = min(duration, turn.endTime)
            guard end > start else { return nil }
            return DiarizationTurn(
                speakerID: turn.speakerID,
                startTime: start,
                endTime: end,
                confidence: min(1, max(0, turn.confidence))
            )
        }
        .sorted {
            if $0.startTime != $1.startTime {
                return $0.startTime < $1.startTime
            }
            return $0.endTime < $1.endTime
        }
    }
}
