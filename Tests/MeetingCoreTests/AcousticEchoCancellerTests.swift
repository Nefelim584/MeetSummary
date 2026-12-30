import Foundation
@testable import MeetingCore
import Testing

@Suite("Acoustic echo canceller", .serialized)
struct AcousticEchoCancellerTests {
    @Test func fftRoundTripPreservesSignalAndImpulse() {
        let n = 512
        let fft = RealFFT(size: n)
        var impulse = [Float](repeating: 0, count: n)
        impulse[0] = 1
        var real = [Float](repeating: 0, count: fft.bins)
        var imag = [Float](repeating: 0, count: fft.bins)
        fft.forward(impulse, realOut: &real, imagOut: &imag)

        for k in 0..<fft.bins {
            #expect(abs(real[k] - 1.0) < 1e-4)
            #expect(abs(imag[k]) < 1e-4)
        }

        // Arbitrary multi-frequency signal round-trip.
        var signal = [Float](repeating: 0, count: n)
        for i in 0..<n {
            signal[i] = Float(
                0.4 * sin(2 * .pi * 7 * Double(i) / Double(n))
                    + 0.3 * cos(2 * .pi * 23 * Double(i) / Double(n))
                    + 0.2 * sin(2 * .pi * 113 * Double(i) / Double(n))
            )
        }
        fft.forward(signal, realOut: &real, imagOut: &imag)
        var reconstructed = [Float](repeating: 0, count: n)
        fft.inverse(real: real, imag: imag, timeOut: &reconstructed)

        var maxErr: Float = 0
        for i in 0..<n {
            maxErr = max(maxErr, abs(signal[i] - reconstructed[i]))
        }
        #expect(maxErr < 1e-5)
    }

    @Test func estimatesPositiveNegativeAndInvertedPolarityDelays() {
        let sr = 16_000.0
        let ref = makeSpeechLikeSignal(count: 64_000, seed: 42, sampleRate: sr)

        // 1. Positive acoustic delay: +65 ms (1040 samples).
        let delaySamples = 1_040
        let echoPos = convolveEcho(
            reference: ref,
            delaySamples: delaySamples,
            taps: [(0, 0.45), (37, -0.18), (112, 0.10), (290, -0.05)],
            nonlinearDrive: 0
        )
        let estPos = AcousticEchoCanceller.estimateDelay(
            mic: echoPos,
            reference: ref,
            baseLag: 0,
            sampleRate: sr
        )
        #expect(estPos.detected)
        #expect(abs(estPos.residualDelaySamples - delaySamples) <= 2)
        #expect(estPos.psr > 10)

        // 2. Inverted polarity (-180 deg) with non-zero metadata offset.
        // system started 0.2s after mic -> baseLag = +3200; echo arrives 40 ms after system -> total lag = 3840.
        let totalLag = 3_200 + 640
        let echoInv = convolveEcho(
            reference: ref,
            delaySamples: totalLag,
            taps: [(0, -0.40), (45, 0.12)],
            nonlinearDrive: 0
        )
        let estInv = AcousticEchoCanceller.estimateDelay(
            mic: echoInv,
            reference: ref,
            baseLag: 3_200,
            sampleRate: sr
        )
        #expect(estInv.detected)
        #expect(abs(estInv.residualDelaySamples - 640) <= 2)

        // 3. Negative residual lag (e.g. slight host-time clock skew of -30 ms).
        let echoNeg = convolveEcho(
            reference: ref,
            delaySamples: 1_600 - 480,
            taps: [(0, 0.35)],
            nonlinearDrive: 0
        )
        let estNeg = AcousticEchoCanceller.estimateDelay(
            mic: echoNeg,
            reference: ref,
            baseLag: 1_600,
            sampleRate: sr
        )
        #expect(estNeg.detected)
        #expect(abs(estNeg.residualDelaySamples - (-480)) <= 2)
    }

    @Test func leavesHeadphoneAudioUntouchedWhenNoEcho() {
        let sr = 16_000.0
        let system = makeSpeechLikeSignal(count: 64_000, seed: 101, sampleRate: sr)
        let mic = makeSpeechLikeSignal(count: 64_000, seed: 202, sampleRate: sr)

        let result = AcousticEchoCanceller.cancelEcho(
            mic: mic,
            reference: system,
            sampleRate: sr
        )

        #expect(!result.echoDetected)
        #expect(result.samples == mic)
    }

    @Test func cancelsPureFarEndEchoWithReverbAndSpeakerNonlinearity() {
        let sr = 16_000.0
        let durationSeconds = 5.0
        let count = Int(durationSeconds * sr)
        let reference = makeSpeechLikeSignal(count: count, seed: 7, sampleRate: sr)

        // Simulate realistic laptop speaker -> room -> built-in mic path:
        // 75 ms hardware+acoustic delay + multi-reflection room impulse response + soft clipping + noise floor.
        let delaySamples = 1_200
        var mic = convolveEcho(
            reference: reference,
            delaySamples: delaySamples,
            taps: [
                (0, 0.42),
                (23, -0.19),
                (67, 0.14),
                (145, -0.09),
                (290, 0.06),
                (520, -0.04),
                (910, 0.025),
            ],
            nonlinearDrive: 1.4
        )
        // Add tiny ambient room noise (~-60 dB).
        var rng = SeededGenerator(seed: 99)
        for i in 0..<mic.count {
            mic[i] += Float.random(in: -0.0005...0.0005, using: &rng)
        }

        let result = AcousticEchoCanceller.cancelEcho(
            mic: mic,
            reference: reference,
            sampleRate: sr
        )

        #expect(result.echoDetected)
        #expect(result.samples.count == mic.count)
        #expect(abs(result.estimatedDelaySeconds - 0.075) < 0.002)
        #expect(result.erleDB > 20)
        // Output RMS must drop drastically below LiveCaption's minSpeechRMS (0.006).
        #expect(result.outputRMS < result.inputRMS * 0.10)
        #expect(result.outputRMS < 0.005)
        #expect(result.samples.allSatisfy { $0.isFinite })
    }

    @Test func preservesNearEndVoiceDuringDoubleTalk() {
        let sr = 16_000.0
        let count = Int(6.0 * sr)
        let reference = makeSpeechLikeSignal(count: count, seed: 11, sampleRate: sr)
        let nearEnd = makeSpeechLikeSignal(count: count, seed: 29, sampleRate: sr)

        // Far-end talks throughout 0..6s; near-end talks only during 2.5..4.5s (double-talk).
        let echo = convolveEcho(
            reference: reference,
            delaySamples: 800,
            taps: [(0, 0.35), (41, -0.14), (130, 0.07)],
            nonlinearDrive: 0.8
        )

        var mic = echo
        let dtStart = Int(2.5 * sr)
        let dtEnd = Int(4.5 * sr)
        for i in dtStart..<dtEnd {
            mic[i] += nearEnd[i] * 0.9
        }

        let result = AcousticEchoCanceller.cancelEcho(
            mic: mic,
            reference: reference,
            sampleRate: sr
        )

        #expect(result.echoDetected)

        // Far-end-only region (0.5..2.0s) should be strongly suppressed.
        let farOnlyInRMS = sliceRMS(mic, range: Int(0.5 * sr)..<Int(2.0 * sr))
        let farOnlyOutRMS = sliceRMS(result.samples, range: Int(0.5 * sr)..<Int(2.0 * sr))
        #expect(farOnlyOutRMS < farOnlyInRMS * 0.15)

        // Double-talk region (2.7..4.3s) should preserve near-end voice with high correlation.
        let evalRange = Int(2.7 * sr)..<Int(4.3 * sr)
        let nearRefSlice = Array(nearEnd[evalRange]).map { $0 * 0.9 }
        let outSlice = Array(result.samples[evalRange])
        let corr = normalizedCorrelation(nearRefSlice, outSlice)
        let outRMS = sliceRMS(result.samples, range: evalRange)
        let nearRMS = sliceRMS(nearRefSlice, range: 0..<nearRefSlice.count)

        #expect(corr > 0.70)
        #expect(outRMS > nearRMS * 0.55)
    }

    @Test func handlesEmptyAndSilentInputsSafely() {
        let empty = AcousticEchoCanceller.cancelEcho(mic: [], reference: [])
        #expect(!empty.echoDetected)
        #expect(empty.samples.isEmpty)

        let silent = [Float](repeating: 0, count: 16_000)
        let speech = makeSpeechLikeSignal(count: 16_000, seed: 5, sampleRate: 16_000)

        let silentMic = AcousticEchoCanceller.cancelEcho(mic: silent, reference: speech)
        #expect(!silentMic.echoDetected)
        #expect(silentMic.samples.count == silent.count)

        let silentRef = AcousticEchoCanceller.cancelEcho(mic: speech, reference: silent)
        #expect(!silentRef.echoDetected)
        #expect(silentRef.samples == speech)
    }

    @Test func liveAudioBufferSliceHandlesWraparoundAndClamping() {
        var buffer = LiveAudioBuffer(sampleRate: 10, maxSamples: 6)
        buffer.append([0, 1, 2, 3, 4]) // indices 0..5
        buffer.discard(2) // head = 2, count = 3, indices 2..5 ([2, 3, 4])
        buffer.append([5, 6, 7]) // wrapped! head = 2, count = 6, indices 2..8 ([2, 3, 4, 5, 6, 7])

        let mid = buffer.slice(fromSampleIndex: 3, count: 4)
        #expect(mid?.startSampleIndex == 3)
        #expect(mid?.samples == [3, 4, 5, 6])

        let clamped = buffer.slice(fromSampleIndex: 0, count: 5)
        #expect(clamped?.startSampleIndex == 2)
        #expect(clamped?.samples == [2, 3, 4])

        let miss = buffer.slice(fromSampleIndex: 20, count: 4)
        #expect(miss == nil)
    }

    @Test func liveCaptionServiceSuppressesSystemEchoOnMicTrack() async throws {
        let sr = 16_000.0
        let count = Int(3.5 * sr)
        let systemAudio = makeSpeechLikeSignal(count: count, seed: 77, sampleRate: sr)
        let micEchoOnly = convolveEcho(
            reference: systemAudio,
            delaySamples: 640, // 40 ms speaker-to-mic delay
            taps: [(0, 0.45), (35, -0.15), (110, 0.08)],
            nonlinearDrive: 1.0
        )

        let tracker = TrackRecordingEngine()
        let config = LiveCaptionConfig(
            windowSeconds: 3.0,
            overlapSeconds: 0.5,
            maxBufferSeconds: 10.0,
            minSpeechRMS: 0.008,
            sourceSampleRate: sr,
            targetSampleRate: Int(sr)
        )
        let service = LiveCaptionService(
            dependencies: LiveCaptionDependencies(
                makeEngine: { tracker },
                resample: { samples, _, _ in samples }
            ),
            config: config
        )

        await service.start()
        // Enqueue both tracks as RecordingSession does when recording without headphones.
        service.enqueue(track: .system, samples: systemAudio, sampleRate: sr)
        service.enqueue(track: .mic, samples: micEchoOnly, sampleRate: sr)

        // Wait briefly for the run loop to drain both tracks.
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let calls = await tracker.sources()
            if calls.contains(.system), service.currentMetrics.bufferedSeconds == 0 {
                break
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        await service.stop()

        let transcribedSources = await tracker.sources()
        #expect(transcribedSources.contains(.system))
        #expect(!transcribedSources.contains(.mic))
    }

    @Test func liveCaptionServicePreservesNearEndSpeechOverSystemEcho() async throws {
        let sr = 16_000.0
        let count = Int(3.5 * sr)
        let systemAudio = makeSpeechLikeSignal(count: count, seed: 88, sampleRate: sr)
        let nearEnd = makeSpeechLikeSignal(count: count, seed: 123, sampleRate: sr)
        var micWithDoubleTalk = convolveEcho(
            reference: systemAudio,
            delaySamples: 640,
            taps: [(0, 0.35), (35, -0.12)],
            nonlinearDrive: 0.8
        )
        for i in 0..<count {
            micWithDoubleTalk[i] += nearEnd[i] * 0.8
        }

        let tracker = TrackRecordingEngine()
        let config = LiveCaptionConfig(
            windowSeconds: 3.0,
            overlapSeconds: 0.5,
            maxBufferSeconds: 10.0,
            minSpeechRMS: 0.008,
            sourceSampleRate: sr,
            targetSampleRate: Int(sr)
        )
        let service = LiveCaptionService(
            dependencies: LiveCaptionDependencies(
                makeEngine: { tracker },
                resample: { samples, _, _ in samples }
            ),
            config: config
        )

        await service.start()
        service.enqueue(track: .system, samples: systemAudio, sampleRate: sr)
        service.enqueue(track: .mic, samples: micWithDoubleTalk, sampleRate: sr)

        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let calls = await tracker.sources()
            if calls.contains(.system) && calls.contains(.mic) {
                break
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        await service.stop()

        let transcribedSources = await tracker.sources()
        #expect(transcribedSources.contains(.system))
        #expect(transcribedSources.contains(.mic))
    }

    @Test func transcriptionServiceCancelsMicEchoUsingSystemTrackAndReusesDecode() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryAECTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let id = UUID()
        let dir = root.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let micURL = dir.appendingPathComponent("mic.wav")
        let sysURL = dir.appendingPathComponent("system.wav")
        try Data("mic-v1".utf8).write(to: micURL)
        try Data("sys-v1".utf8).write(to: sysURL)

        let sr = 16_000.0
        let count = Int(4.0 * sr)
        let sysSamples = makeSpeechLikeSignal(count: count, seed: 33, sampleRate: sr)
        let micEchoSamples = convolveEcho(
            reference: sysSamples,
            delaySamples: 800,
            taps: [(0, 0.45), (30, -0.15)],
            nonlinearDrive: 0.8
        )

        let decodeCounter = DecodeCounter()
        let segmenter = ThresholdSegmenter(minRMS: 0.01)
        let engine = TrackRecordingEngine()

        let deps = TranscriptionDependencies(
            makeEngine: { engine },
            makeSegmenter: { segmenter },
            convertAudio: { url in
                decodeCounter.record(url.lastPathComponent)
                return url.lastPathComponent == "system.wav" ? sysSamples : micEchoSamples
            },
            cacheDirectory: root.appendingPathComponent("Cache", isDirectory: true),
            modelDirectory: root.appendingPathComponent("Models", isDirectory: true)
        )

        let now = Date()
        let meeting = MeetingMetadata(
            id: id,
            title: "Speaker echo test",
            createdAt: now,
            updatedAt: now,
            macOSVersion: "15.0",
            status: .finished,
            durationSeconds: 4.0,
            directory: dir.path,
            tracks: [
                AudioTrackMetadata(
                    kind: .mic,
                    fileName: "mic.wav",
                    sampleRate: 48_000,
                    channelCount: 1,
                    durationSeconds: 4.0,
                    firstHostTime: 1_000,
                    startOffsetSeconds: 0
                ),
                AudioTrackMetadata(
                    kind: .system,
                    fileName: "system.wav",
                    sampleRate: 48_000,
                    channelCount: 2,
                    durationSeconds: 4.0,
                    firstHostTime: 1_000,
                    startOffsetSeconds: 0
                ),
            ]
        )

        let service = TranscriptionService(dependencies: deps)
        let result = try await service.transcribe(meeting: meeting, tracks: [.mic, .system])

        // Mic echo was cancelled below VAD threshold -> mic has no speech segments; system is transcribed.
        #expect(result.transcript.track(.mic)?.segments.isEmpty == true)
        #expect(result.transcript.track(.system)?.segments.isEmpty == false)
        // system.wav must only be decoded ONCE across mic AEC + system transcription.
        #expect(decodeCounter.count(for: "system.wav") == 1)
        #expect(decodeCounter.count(for: "mic.wav") == 1)

        // Changing system.wav must invalidate the cached mic track.
        try Data("sys-v2".utf8).write(to: sysURL)
        let second = try await service.transcribe(meeting: meeting, tracks: [.mic])
        #expect(second.transcript.track(.mic)?.cached == false)
        #expect(second.transcript.metrics.cacheMisses == 1)
    }
}

// MARK: - Synthetic Speech & Acoustic Helpers

private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 1 : seed
    }

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }
}

/// Generates a broadband speech-like signal (colored noise modulated by syllable envelopes
/// + pitched harmonic bursts) that has realistic spectral & temporal dynamics for AEC tests.
private func makeSpeechLikeSignal(count: Int, seed: UInt64, sampleRate: Double) -> [Float] {
    var rng = SeededGenerator(seed: seed)
    var out = [Float](repeating: 0, count: count)

    // Simple 2-pole resonator state for speech-like formant coloring (around 600–2500 Hz).
    var y1: Float = 0
    var y2: Float = 0
    var lp: Float = 0

    for i in 0..<count {
        let t = Double(i) / sampleRate
        // Syllable-rate amplitude modulation (~3.5 Hz) with short pauses.
        let mod = 0.5 + 0.5 * sin(2 * .pi * 3.2 * t + Double(seed % 7))
        let env = Float(max(0, mod - 0.15) / 0.85)

        let white = Float.random(in: -1...1, using: &rng)
        // Bandpass-colored speech texture.
        let bp = 0.25 * white + 1.15 * y1 - 0.55 * y2
        y2 = y1
        y1 = bp
        lp = 0.65 * lp + 0.35 * bp

        // Add subtle pitched formant glide.
        let f0 = 140.0 + 35.0 * sin(2 * .pi * 1.1 * t + Double(seed % 5))
        let harmonic = Float(0.12 * sin(2 * .pi * f0 * t) + 0.08 * sin(2 * .pi * 2 * f0 * t))

        out[i] = max(-0.85, min(0.85, env * (0.45 * lp + harmonic)))
    }
    return out
}

private func convolveEcho(
    reference: [Float],
    delaySamples: Int,
    taps: [(offset: Int, gain: Float)],
    nonlinearDrive: Float
) -> [Float] {
    var out = [Float](repeating: 0, count: reference.count)
    for i in 0..<reference.count {
        var acc: Float = 0
        for tap in taps {
            let srcIdx = i - delaySamples - tap.offset
            if srcIdx >= 0 && srcIdx < reference.count {
                var x = reference[srcIdx]
                if nonlinearDrive > 0 {
                    // Simulate speaker soft clipping / harmonic distortion.
                    x = tanhf(x * nonlinearDrive) / nonlinearDrive
                }
                acc += tap.gain * x
            }
        }
        out[i] = acc
    }
    return out
}

private func sliceRMS(_ samples: [Float], range: Range<Int>) -> Float {
    var sumSq: Double = 0
    for i in range {
        let v = Double(samples[i])
        sumSq += v * v
    }
    return Float(sqrt(sumSq / Double(max(1, range.count))))
}

private func normalizedCorrelation(_ a: [Float], _ b: [Float]) -> Float {
    let n = min(a.count, b.count)
    guard n > 0 else { return 0 }
    var dot: Double = 0
    var ea: Double = 0
    var eb: Double = 0
    for i in 0..<n {
        let va = Double(a[i])
        let vb = Double(b[i])
        dot += va * vb
        ea += va * va
        eb += vb * vb
    }
    let denom = sqrt(ea * eb)
    return denom > 1e-12 ? Float(dot / denom) : 0
}

private actor TrackRecordingEngine: ASREngine {
    nonisolated let descriptor = ASREngineDescriptor(
        engine: "test-asr",
        modelVersion: "test",
        modelPath: "/tmp/models",
        sampleRate: 16_000
    )
    private var recordedSources: [TrackKind] = []

    func loadModels(progress: @escaping @Sendable (String) -> Void) async throws {}

    func transcribe(samples: [Float], source: TrackKind) async throws -> ASRChunkResult {
        recordedSources.append(source)
        return ASRChunkResult(
            text: source == .mic ? "me speaking" : "them speaking",
            tokens: [
                ASRToken(
                    text: source == .mic ? " me" : " them",
                    startTime: 0.2,
                    endTime: 0.6,
                    confidence: 0.9
                ),
            ],
            confidence: 0.9,
            processingTime: 0.01,
            audioDuration: Double(samples.count) / 16_000
        )
    }

    func unload() async {}

    func sources() -> [TrackKind] {
        recordedSources
    }
}

private struct ThresholdSegmenter: SpeechSegmenting {
    let minRMS: Float

    func segments(
        in samples: [Float],
        config: SpeechSegmentationConfig
    ) async throws -> [SpeechSegment] {
        let rms = sliceRMS(samples, range: 0..<samples.count)
        guard rms >= minRMS else { return [] }
        return [SpeechSegment(startTime: 0, endTime: Double(samples.count) / 16_000)]
    }
}

private final class DecodeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    func record(_ name: String) {
        lock.withLock { counts[name, default: 0] += 1 }
    }

    func count(for name: String) -> Int {
        lock.withLock { counts[name, default: 0] }
    }
}
