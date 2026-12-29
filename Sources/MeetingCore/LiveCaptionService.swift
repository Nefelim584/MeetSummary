import AVFoundation
import FluidAudio
import Foundation

public struct LiveCaptionDependencies: Sendable {
    public var makeEngine: @Sendable () async throws -> any ASREngine
    public var resample: @Sendable ([Float], Double, Int) throws -> [Float]
    public var pauseReason: @Sendable () -> String?

    public init(
        makeEngine: @escaping @Sendable () async throws -> any ASREngine,
        resample: @escaping @Sendable ([Float], Double, Int) throws -> [Float],
        pauseReason: @escaping @Sendable () -> String? = { nil }
    ) {
        self.makeEngine = makeEngine
        self.resample = resample
        self.pauseReason = pauseReason
    }

    public static func live(paths: Paths) -> LiveCaptionDependencies {
        let modelDirectory = paths.models.appendingPathComponent(
            ASRModelInfo.modelFolderName,
            isDirectory: true
        )
        let resampler = LiveCaptionResampler()
        return LiveCaptionDependencies(
            makeEngine: {
                ParakeetUltraEngine(modelDirectory: modelDirectory)
            },
            resample: { samples, sourceRate, targetRate in
                try resampler.resample(
                    samples,
                    sourceRate: sourceRate,
                    targetRate: targetRate
                )
            },
            pauseReason: {
                if ProcessInfo.processInfo.isLowPowerModeEnabled {
                    return "Low Power Mode"
                }
                switch ProcessInfo.processInfo.thermalState {
                case .serious, .critical:
                    return "thermal pressure"
                default:
                    return nil
                }
            }
        )
    }
}

/// Near-live captions over sliding windows. The service owns the ASR engine
/// only while recording; the offline pass remains the source of truth.
public final class LiveCaptionService: @unchecked Sendable {
    public let events: AsyncStream<LiveCaptionEvent>

    private let eventContinuation: AsyncStream<LiveCaptionEvent>.Continuation
    private let config: LiveCaptionConfig
    private let dependencies: LiveCaptionDependencies
    private let lock = NSLock()

    private var wakeContinuation: AsyncStream<Void>.Continuation?
    private var buffers: [TrackKind: LiveAudioBuffer]
    private var systemHistory: LiveAudioBuffer
    private var pending: [TrackKind: LiveCaptionSegment] = [:]
    private var finalizedText: [TrackKind: String] = [:]
    private var engine: (any ASREngine)?
    private var runTask: Task<Void, Never>?
    private var status: LiveCaptionStatus = .disabled
    private var metrics: LiveCaptionMetrics = .zero
    private var running = false
    private var stopRequested = false
    private var warnedSampleRate = false

    public init(
        dependencies: LiveCaptionDependencies,
        config: LiveCaptionConfig = LiveCaptionConfig()
    ) {
        self.dependencies = dependencies
        self.config = config

        var eventContinuation: AsyncStream<LiveCaptionEvent>.Continuation!
        self.events = AsyncStream(bufferingPolicy: .bufferingNewest(256)) {
            eventContinuation = $0
        }
        self.eventContinuation = eventContinuation

        self.buffers = Dictionary(uniqueKeysWithValues: TrackKind.allCases.map {
            ($0, LiveAudioBuffer(
                sampleRate: config.sourceSampleRate,
                maxSamples: config.maxBufferSamples
            ))
        })
        let historySamples = max(
            config.maxBufferSamples,
            Int((15.0 * config.sourceSampleRate).rounded())
        )
        self.systemHistory = LiveAudioBuffer(
            sampleRate: config.sourceSampleRate,
            maxSamples: historySamples
        )
    }

    deinit {
        eventContinuation.finish()
        wakeContinuation?.finish()
    }

    public var currentStatus: LiveCaptionStatus {
        lock.withLock { status }
    }

    public var currentMetrics: LiveCaptionMetrics {
        lock.withLock { metrics }
    }

    public func start() async {
        let alreadyRunning = lock.withLock { () -> Bool in
            guard !running else { return true }
            running = true
            stopRequested = false
            warnedSampleRate = false
            status = .loading("Loading live ASR…")
            metrics = .zero
            pending.removeAll()
            finalizedText.removeAll()
            for track in TrackKind.allCases {
                buffers[track]?.reset()
            }
            systemHistory.reset()
            return false
        }
        guard !alreadyRunning else { return }

        if Task.isCancelled {
            lock.withLock {
                running = false
                status = .stopped
            }
            emit(.status(.stopped))
            return
        }

        emit(.status(.loading("Loading live ASR…")))
        emit(.metrics(.zero))

        var createdEngine: (any ASREngine)?
        do {
            let engine = try await dependencies.makeEngine()
            createdEngine = engine
            try await engine.loadModels { [weak self] message in
                self?.updateLoadingStatus(message)
            }

            let shouldStop = lock.withLock { () -> Bool in
                let stop = stopRequested || !running || Task.isCancelled
                if !stop {
                    self.engine = engine
                    status = .listening
                } else {
                    running = false
                }
                return stop
            }

            if shouldStop {
                await engine.unload()
                lock.withLock { status = .stopped }
                emit(.status(.stopped))
                return
            }

            emit(.status(.listening))
            startRunLoop()
        } catch {
            if let createdEngine {
                await createdEngine.unload()
            }
            let cancelled = Task.isCancelled || (error is CancellationError) || lock.withLock { stopRequested }
            if cancelled {
                lock.withLock {
                    running = false
                    status = .stopped
                }
                emit(.status(.stopped))
                return
            }
            lock.withLock {
                running = false
                status = .failed(error.localizedDescription)
            }
            emit(.warning("Live captions unavailable: \(error.localizedDescription)"))
            emit(.status(.failed(error.localizedDescription)))
        }
    }

    public func stop() async {
        let result = lock.withLock {
            () -> (didStop: Bool, task: Task<Void, Never>?, wake: AsyncStream<Void>.Continuation?) in
            guard running else { return (false, nil, nil) }
            running = false
            stopRequested = true
            let task = runTask
            runTask = nil
            let wake = wakeContinuation
            wakeContinuation = nil
            return (true, task, wake)
        }
        guard result.didStop else { return }

        result.wake?.finish()
        result.task?.cancel()
        await result.task?.value

        for track in TrackKind.allCases {
            finalizePending(track: track)
        }

        let state = lock.withLock { () -> ((any ASREngine)?, LiveCaptionMetrics) in
            let engine = self.engine
            self.engine = nil
            status = .stopped
            metrics.bufferedSeconds = 0
            return (engine, metrics)
        }

        await state.0?.unload()
        emit(.status(.stopped))
        emit(.metrics(state.1))
    }

    /// Called from capture callbacks. The bounded buffer and the window loop
    /// provide backpressure; slow ASR drops the oldest audio.
    public func enqueue(track: TrackKind, samples: [Float], sampleRate: Double) {
        guard !samples.isEmpty else { return }

        let outcome = lock.withLock { () -> EnqueueOutcome in
            guard running else { return .ignored }
            if case .paused = status {
                return .ignored
            }
            guard abs(sampleRate - config.sourceSampleRate) < 1 else {
                let warn = !warnedSampleRate
                warnedSampleRate = true
                return .rateMismatch(warn: warn)
            }

            var dropped = 0
            if var buffer = buffers[track] {
                dropped = buffer.append(samples)
                buffers[track] = buffer
            }
            if track == .system {
                systemHistory.append(samples)
            }
            if dropped > 0 {
                metrics.droppedSamples += dropped
                metrics.chunksDropped += 1
            }
            let ready = (buffers[track]?.count ?? 0) >= config.windowSamples
            return .enqueued(dropped: dropped, ready: ready, wake: ready ? wakeContinuation : nil)
        }

        switch outcome {
        case .ignored:
            return
        case .rateMismatch(let warn):
            if warn {
                emit(.warning(
                    "Live captions expected \(Int(config.sourceSampleRate)) Hz, "
                        + "got \(Int(sampleRate)) Hz"
                ))
            }
        case .enqueued(let dropped, _, let wake):
            if dropped > 0 {
                emitMetrics()
            }
            wake?.yield(())
        }
    }

    // MARK: - Run loop

    private enum EnqueueOutcome {
        case ignored
        case rateMismatch(warn: Bool)
        case enqueued(dropped: Int, ready: Bool, wake: AsyncStream<Void>.Continuation?)
    }

    private struct Job {
        let track: TrackKind
        let samples: [Float]
        let startTime: TimeInterval
        let endTime: TimeInterval
        let windowSamples: Int
        let referenceSamples: [Float]?
        let referenceStartTime: TimeInterval
    }

    private func startRunLoop() {
        let existing = lock.withLock { runTask }
        guard existing == nil else { return }

        var freshContinuation: AsyncStream<Void>.Continuation!
        let freshStream = AsyncStream<Void>(bufferingPolicy: .bufferingNewest(1)) {
            freshContinuation = $0
        }

        let task = Task { [weak self] in
            guard let self else { return }
            await self.runLoop(wakeStream: freshStream)
        }

        let shouldCancel = lock.withLock { () -> Bool in
            guard runTask == nil, running, !stopRequested else { return true }
            wakeContinuation?.finish()
            wakeContinuation = freshContinuation
            runTask = task
            return false
        }
        if shouldCancel {
            freshContinuation.finish()
            task.cancel()
        }
    }

    private func runLoop(wakeStream: AsyncStream<Void>) async {
        var iterator = wakeStream.makeAsyncIterator()

        while !Task.isCancelled {
            if let reason = dependencies.pauseReason() {
                pauseAndClearBuffers(reason: reason)
                do {
                    try await Task.sleep(for: .milliseconds(500))
                } catch {
                    break
                }
                continue
            }
            if case .paused = currentStatus {
                setStatus(.listening)
            }

            if let job = nextJob() {
                await process(job)
            } else {
                guard await iterator.next() != nil else { break }
            }
        }
    }

    private func pauseAndClearBuffers(reason: String) {
        let changed = lock.withLock { () -> Bool in
            let newStatus = LiveCaptionStatus.paused(reason)
            let didChange = status != newStatus
            status = newStatus
            for track in TrackKind.allCases {
                buffers[track]?.clearSamples()
            }
            systemHistory.clearSamples()
            metrics.bufferedSeconds = 0
            return didChange
        }
        if changed {
            emit(.status(.paused(reason)))
            emitMetrics()
        }
    }

    private func nextJob() -> Job? {
        lock.withLock { () -> Job? in
            var bestTrack: TrackKind?
            var bestStart = Double.infinity
            for track in TrackKind.allCases {
                guard let buffer = buffers[track], buffer.count >= config.windowSamples else {
                    continue
                }
                if buffer.startTime < bestStart {
                    bestStart = buffer.startTime
                    bestTrack = track
                }
            }

            guard
                let track = bestTrack,
                let buffer = buffers[track],
                let samples = buffer.peek(count: config.windowSamples)
            else {
                return nil
            }

            var refSamples: [Float]?
            var refStartTime: TimeInterval = 0
            if track == .mic, systemHistory.count > 0 {
                let marginSamples = Int((0.5 * config.sourceSampleRate).rounded())
                if let slice = systemHistory.slice(
                    fromSampleIndex: buffer.startSampleIndex - marginSamples,
                    count: config.windowSamples + marginSamples * 2
                ) {
                    refSamples = slice.samples
                    refStartTime = Double(slice.startSampleIndex) / config.sourceSampleRate
                }
            }

            return Job(
                track: track,
                samples: samples,
                startTime: buffer.startTime,
                endTime: buffer.startTime + config.windowSeconds,
                windowSamples: config.windowSamples,
                referenceSamples: refSamples,
                referenceStartTime: refStartTime
            )
        }
    }

    private func process(_ job: Job) async {
        let resampled: [Float]
        do {
            resampled = try dependencies.resample(
                job.samples,
                config.sourceSampleRate,
                config.targetSampleRate
            )
        } catch {
            advance(job, samples: job.windowSamples)
            emit(.warning("Live resampling failed: \(error.localizedDescription)"))
            emitMetrics()
            return
        }

        guard !resampled.isEmpty else {
            advance(job, samples: job.windowSamples)
            emitMetrics()
            return
        }

        var speechSamples = resampled
        if job.track == .mic, let rawReference = job.referenceSamples, !rawReference.isEmpty {
            if let resampledRef = try? dependencies.resample(
                rawReference,
                config.sourceSampleRate,
                config.targetSampleRate
            ), !resampledRef.isEmpty {
                let aec = AcousticEchoCanceller.cancelEcho(
                    mic: speechSamples,
                    reference: resampledRef,
                    micOffsetSeconds: job.startTime,
                    referenceOffsetSeconds: job.referenceStartTime,
                    sampleRate: Double(config.targetSampleRate)
                )
                speechSamples = aec.samples
            }
        }

        if Self.rms(speechSamples) < config.minSpeechRMS {
            finalizePending(track: job.track)
            advance(job, samples: job.windowSamples)
            emitMetrics()
            return
        }

        guard let engine = currentEngine() else {
            advance(job, samples: config.advanceSamples)
            emitMetrics()
            return
        }

        let startedAt = Date()
        do {
            let result = try await engine.transcribe(samples: speechSamples, source: job.track)
            let latency = Date().timeIntervalSince(startedAt)
            advance(job, samples: config.advanceSamples)

            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty {
                recordLatency(latency)
            } else {
                emitResult(
                    track: job.track,
                    text: text,
                    start: job.startTime,
                    end: job.endTime,
                    confidence: result.confidence,
                    latency: latency
                )
            }
        } catch {
            advance(job, samples: config.advanceSamples)
            lock.withLock { metrics.chunksFailed += 1 }
            emit(.warning("Live ASR chunk failed: \(error.localizedDescription)"))
            emitMetrics()
        }
    }

    private func currentEngine() -> (any ASREngine)? {
        lock.withLock { engine }
    }

    private func advance(_ job: Job, samples: Int) {
        lock.withLock {
            buffers[job.track]?.discard(samples)
            metrics.audioSeconds += Double(samples) / config.sourceSampleRate
        }
    }

    private func emitResult(
        track: TrackKind,
        text: String,
        start: TimeInterval,
        end: TimeInterval,
        confidence: Float,
        latency: TimeInterval
    ) {
        let result = lock.withLock {
            () -> (final: LiveCaptionSegment?, volatile: LiveCaptionSegment?, snapshot: LiveCaptionMetrics) in
            var finalSegment: LiveCaptionSegment?
            var volatileSegment: LiveCaptionSegment?

            if let previous = pending[track] {
                finalSegment = previous.finalized()
                finalizedText[track] = previous.text
            }

            let merged = LiveTextMerger.merge(
                previous: finalizedText[track] ?? "",
                next: text
            )
            if merged.isEmpty {
                pending.removeValue(forKey: track)
            } else {
                let segment = LiveCaptionSegment(
                    track: track,
                    startTime: start,
                    endTime: end,
                    text: merged,
                    confidence: confidence,
                    isFinal: false
                )
                pending[track] = segment
                volatileSegment = segment
            }

            metrics.chunksProcessed += 1
            metrics.processingSeconds += latency
            metrics.lastChunkLatency = latency
            metrics.endToEndLag = latency + config.windowSeconds
            metrics.realTimeFactor = metrics.audioSeconds > 0
                ? metrics.processingSeconds / metrics.audioSeconds
                : 0
            metrics.bufferedSeconds = bufferedSecondsLocked()
            return (finalSegment, volatileSegment, metrics)
        }

        if let final = result.final {
            emit(.segment(final))
        }
        if let volatile = result.volatile {
            emit(.segment(volatile))
        }
        emit(.metrics(result.snapshot))
    }

    private func recordLatency(_ latency: TimeInterval) {
        let snapshot = lock.withLock { () -> LiveCaptionMetrics in
            metrics.chunksProcessed += 1
            metrics.processingSeconds += latency
            metrics.lastChunkLatency = latency
            metrics.endToEndLag = latency + config.windowSeconds
            metrics.realTimeFactor = metrics.audioSeconds > 0
                ? metrics.processingSeconds / metrics.audioSeconds
                : 0
            metrics.bufferedSeconds = bufferedSecondsLocked()
            return metrics
        }
        emit(.metrics(snapshot))
    }

    private func finalizePending(track: TrackKind) {
        let segment = lock.withLock { () -> LiveCaptionSegment? in
            guard let segment = pending.removeValue(forKey: track) else { return nil }
            finalizedText[track] = segment.text
            return segment
        }
        if let segment {
            emit(.segment(segment.finalized()))
        }
    }

    private func emitMetrics() {
        let snapshot = lock.withLock { () -> LiveCaptionMetrics in
            metrics.bufferedSeconds = bufferedSecondsLocked()
            return metrics
        }
        emit(.metrics(snapshot))
    }

    private func bufferedSecondsLocked() -> Double {
        let maxCount = buffers.values.map(\.count).max() ?? 0
        return Double(maxCount) / config.sourceSampleRate
    }

    private func setStatus(_ newStatus: LiveCaptionStatus) {
        let changed = lock.withLock { () -> Bool in
            guard status != newStatus else { return false }
            status = newStatus
            return true
        }
        if changed {
            emit(.status(newStatus))
        }
    }

    private func updateLoadingStatus(_ message: String) {
        let changed = lock.withLock { () -> Bool in
            guard case .loading = status else { return false }
            status = .loading(message)
            return true
        }
        if changed {
            emit(.status(.loading(message)))
        }
    }

    private func emit(_ event: LiveCaptionEvent) {
        eventContinuation.yield(event)
    }

    private static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        return samples.withUnsafeBufferPointer { buffer in
            AudioLevels.rms(buffer.baseAddress!, count: buffer.count)
        }
    }
}

final class LiveCaptionResampler: @unchecked Sendable {
    private struct Cache {
        let sourceRate: Double
        let targetRate: Int
        let inputFormat: AVAudioFormat
        let outputFormat: AVAudioFormat
        let converter: AVAudioConverter
    }

    private let lock = NSLock()
    private var cache: Cache?

    func resample(
        _ samples: [Float],
        sourceRate: Double,
        targetRate: Int
    ) throws -> [Float] {
        guard !samples.isEmpty else { return [] }
        if Int(sourceRate.rounded()) == targetRate {
            return samples
        }

        return try lock.withLock {
            let active = try cachedConverter(sourceRate: sourceRate, targetRate: targetRate)
            active.converter.reset()

            guard
                let inputBuffer = AVAudioPCMBuffer(
                    pcmFormat: active.inputFormat,
                    frameCapacity: AVAudioFrameCount(samples.count)
                ),
                let inputChannel = inputBuffer.floatChannelData?[0]
            else {
                throw LiveCaptionError.resampleFormat
            }
            inputBuffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { source in
                guard let base = source.baseAddress else { return }
                inputChannel.update(from: base, count: source.count)
            }

            let ratio = Double(targetRate) / sourceRate
            let expectedFrames = Int(ceil(Double(samples.count) * ratio))
            let chunkCapacity = AVAudioFrameCount(max(1_024, expectedFrames + 64))
            var output: [Float] = []
            output.reserveCapacity(expectedFrames + 64)

            var supplied = false
            while true {
                guard let outputBuffer = AVAudioPCMBuffer(
                    pcmFormat: active.outputFormat,
                    frameCapacity: chunkCapacity
                ) else {
                    throw LiveCaptionError.resampleFormat
                }

                var conversionError: NSError?
                let status = active.converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
                    if supplied {
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    supplied = true
                    outStatus.pointee = .haveData
                    return inputBuffer
                }

                if status == .error || conversionError != nil {
                    throw LiveCaptionError.resampleFormat
                }

                let frameCount = Int(outputBuffer.frameLength)
                if frameCount > 0, let outChannel = outputBuffer.floatChannelData?[0] {
                    output.append(contentsOf: UnsafeBufferPointer(start: outChannel, count: frameCount))
                }
                if status == .endOfStream || frameCount == 0 {
                    break
                }
            }
            return output
        }
    }

    private func cachedConverter(sourceRate: Double, targetRate: Int) throws -> Cache {
        if let cache,
           abs(cache.sourceRate - sourceRate) < 0.5,
           cache.targetRate == targetRate {
            return cache
        }
        guard
            let inputFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sourceRate,
                channels: 1,
                interleaved: false
            ),
            let outputFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: Double(targetRate),
                channels: 1,
                interleaved: false
            ),
            let converter = AVAudioConverter(from: inputFormat, to: outputFormat)
        else {
            throw LiveCaptionError.resampleFormat
        }
        let fresh = Cache(
            sourceRate: sourceRate,
            targetRate: targetRate,
            inputFormat: inputFormat,
            outputFormat: outputFormat,
            converter: converter
        )
        self.cache = fresh
        return fresh
    }
}

public enum LiveCaptionError: Error, LocalizedError, Sendable {
    case resampleFormat

    public var errorDescription: String? {
        switch self {
        case .resampleFormat:
            return "Could not create the live-caption audio format."
        }
    }
}
