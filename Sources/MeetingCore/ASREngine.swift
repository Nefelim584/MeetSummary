import Foundation

public struct ASREngineDescriptor: Sendable, Equatable {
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

public struct ASRToken: Sendable, Equatable {
    public var text: String
    public var startTime: TimeInterval
    public var endTime: TimeInterval
    public var confidence: Float

    public init(
        text: String,
        startTime: TimeInterval,
        endTime: TimeInterval,
        confidence: Float
    ) {
        self.text = text
        self.startTime = startTime
        self.endTime = endTime
        self.confidence = confidence
    }
}

public struct ASRChunkResult: Sendable, Equatable {
    public var text: String
    public var tokens: [ASRToken]
    public var confidence: Float
    public var processingTime: TimeInterval
    public var audioDuration: TimeInterval

    public init(
        text: String,
        tokens: [ASRToken],
        confidence: Float,
        processingTime: TimeInterval,
        audioDuration: TimeInterval
    ) {
        self.text = text
        self.tokens = tokens
        self.confidence = confidence
        self.processingTime = processingTime
        self.audioDuration = audioDuration
    }
}

public enum ASREngineError: Error, LocalizedError, Sendable {
    case notLoaded
    case loadFailed(String)
    case transcriptionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notLoaded:
            return "ASR models are not loaded."
        case .loadFailed(let message):
            return "Could not load the Parakeet ASR models: \(message)"
        case .transcriptionFailed(let message):
            return "ASR transcription failed: \(message)"
        }
    }
}

public protocol ASREngine: Sendable {
    nonisolated var descriptor: ASREngineDescriptor { get }
    func loadModels(progress: @escaping @Sendable (String) -> Void) async throws
    func transcribe(samples: [Float], source: TrackKind) async throws -> ASRChunkResult
    func unload() async
}
