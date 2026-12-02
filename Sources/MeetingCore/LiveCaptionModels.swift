import Foundation

public struct LiveCaptionConfig: Sendable, Equatable {
    public var windowSeconds: TimeInterval
    public var overlapSeconds: TimeInterval
    public var maxBufferSeconds: TimeInterval
    public var minSpeechRMS: Float
    public var sourceSampleRate: Double
    public var targetSampleRate: Int

    public init(
        windowSeconds: TimeInterval = 3.0,
        overlapSeconds: TimeInterval = 0.5,
        maxBufferSeconds: TimeInterval = 10.0,
        minSpeechRMS: Float = 0.006,
        sourceSampleRate: Double = 48_000,
        targetSampleRate: Int = 16_000
    ) {
        self.windowSeconds = max(0.5, windowSeconds)
        self.overlapSeconds = min(max(0, overlapSeconds), self.windowSeconds * 0.5)
        self.maxBufferSeconds = max(self.windowSeconds, maxBufferSeconds)
        self.minSpeechRMS = max(0, minSpeechRMS)
        self.sourceSampleRate = max(1, sourceSampleRate)
        self.targetSampleRate = max(1, targetSampleRate)
    }

    public var advanceSeconds: TimeInterval {
        max(0.25, windowSeconds - overlapSeconds)
    }

    var windowSamples: Int {
        max(1, Int((windowSeconds * sourceSampleRate).rounded()))
    }

    var advanceSamples: Int {
        max(1, Int((advanceSeconds * sourceSampleRate).rounded()))
    }

    var maxBufferSamples: Int {
        max(windowSamples, Int((maxBufferSeconds * sourceSampleRate).rounded()))
    }
}

public enum LiveCaptionStatus: Sendable, Equatable {
    case disabled
    case loading(String)
    case listening
    case paused(String)
    case stopped
    case failed(String)
}

public struct LiveCaptionSegment: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var track: TrackKind
    public var startTime: TimeInterval
    public var endTime: TimeInterval
    public var text: String
    public var confidence: Float
    public var isFinal: Bool

    public init(
        id: UUID = UUID(),
        track: TrackKind,
        startTime: TimeInterval,
        endTime: TimeInterval,
        text: String,
        confidence: Float,
        isFinal: Bool
    ) {
        self.id = id
        self.track = track
        self.startTime = startTime
        self.endTime = endTime
        self.text = text
        self.confidence = confidence
        self.isFinal = isFinal
    }

    func finalized() -> LiveCaptionSegment {
        var copy = self
        copy.isFinal = true
        return copy
    }
}

public struct LiveCaptionMetrics: Sendable, Equatable {
    public var chunksProcessed: Int
    public var chunksFailed: Int
    public var chunksDropped: Int
    public var audioSeconds: Double
    public var processingSeconds: Double
    public var lastChunkLatency: Double
    public var endToEndLag: Double
    public var realTimeFactor: Double
    public var droppedSamples: Int
    public var bufferedSeconds: Double

    public init(
        chunksProcessed: Int = 0,
        chunksFailed: Int = 0,
        chunksDropped: Int = 0,
        audioSeconds: Double = 0,
        processingSeconds: Double = 0,
        lastChunkLatency: Double = 0,
        endToEndLag: Double = 0,
        realTimeFactor: Double = 0,
        droppedSamples: Int = 0,
        bufferedSeconds: Double = 0
    ) {
        self.chunksProcessed = chunksProcessed
        self.chunksFailed = chunksFailed
        self.chunksDropped = chunksDropped
        self.audioSeconds = audioSeconds
        self.processingSeconds = processingSeconds
        self.lastChunkLatency = lastChunkLatency
        self.endToEndLag = endToEndLag
        self.realTimeFactor = realTimeFactor
        self.droppedSamples = droppedSamples
        self.bufferedSeconds = bufferedSeconds
    }

    public static let zero = LiveCaptionMetrics()
}

public enum LiveCaptionEvent: Sendable, Equatable {
    case status(LiveCaptionStatus)
    case segment(LiveCaptionSegment)
    case metrics(LiveCaptionMetrics)
    case warning(String)
}
