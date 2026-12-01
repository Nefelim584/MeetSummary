import FluidAudio
import Foundation

public struct SpeechSegment: Sendable, Equatable {
    public var startTime: TimeInterval
    public var endTime: TimeInterval

    public var duration: TimeInterval {
        endTime - startTime
    }

    public init(startTime: TimeInterval, endTime: TimeInterval) {
        self.startTime = startTime
        self.endTime = endTime
    }
}

public struct SpeechSegmentationConfig: Sendable, Equatable {
    public var minSpeechDuration: TimeInterval
    public var minSilenceDuration: TimeInterval
    public var maxSpeechDuration: TimeInterval
    public var speechPadding: TimeInterval
    public var silenceThresholdForSplit: Float

    public init(
        minSpeechDuration: TimeInterval = 0.2,
        minSilenceDuration: TimeInterval = 0.6,
        maxSpeechDuration: TimeInterval = 18,
        speechPadding: TimeInterval = 0.15,
        silenceThresholdForSplit: Float = 0.3
    ) {
        self.minSpeechDuration = minSpeechDuration
        self.minSilenceDuration = minSilenceDuration
        self.maxSpeechDuration = maxSpeechDuration
        self.speechPadding = speechPadding
        self.silenceThresholdForSplit = silenceThresholdForSplit
    }

    public static let meeting = SpeechSegmentationConfig()

    var cacheKey: String {
        "\(ModelNames.VAD.sileroVad)|vad-2|\(minSpeechDuration)|\(minSilenceDuration)|"
            + "\(maxSpeechDuration)|\(speechPadding)|\(silenceThresholdForSplit)|"
            + "\(VadConfig.default.defaultThreshold)"
    }

    var fluidConfig: VadSegmentationConfig {
        VadSegmentationConfig(
            minSpeechDuration: minSpeechDuration,
            minSilenceDuration: minSilenceDuration,
            maxSpeechDuration: maxSpeechDuration,
            speechPadding: speechPadding,
            silenceThresholdForSplit: silenceThresholdForSplit
        )
    }
}

public enum SpeechSegmentationError: Error, LocalizedError, Sendable {
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .failed(let message):
            return "Speech segmentation failed: \(message)"
        }
    }
}

public protocol SpeechSegmenting: Sendable {
    func segments(
        in samples: [Float],
        config: SpeechSegmentationConfig
    ) async throws -> [SpeechSegment]
}

public struct FluidSpeechSegmenter: SpeechSegmenting {
    private let manager: VadManager

    public init(manager: VadManager) {
        self.manager = manager
    }

    public func segments(
        in samples: [Float],
        config: SpeechSegmentationConfig
    ) async throws -> [SpeechSegment] {
        do {
            let segments = try await manager.segmentSpeech(
                samples,
                config: config.fluidConfig
            )
            return segments.map {
                SpeechSegment(startTime: $0.startTime, endTime: $0.endTime)
            }
        } catch {
            throw SpeechSegmentationError.failed(error.localizedDescription)
        }
    }
}
