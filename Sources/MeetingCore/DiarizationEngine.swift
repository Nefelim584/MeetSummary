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
