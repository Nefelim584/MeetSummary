import Accelerate
import Foundation

public struct EchoCancellationConfig: Sendable, Equatable {
    /// Adaptive filter hop/block size in samples (256 = 16 ms at 16 kHz).
    public var blockSize: Int
    /// Number of frequency-domain filter partitions (12 * 16 ms = 192 ms tail).
    public var partitions: Int
    /// Causal pre-delay margin before the estimated direct-path echo peak.
    public var preDelaySamples: Int
    /// Minimum residual acoustic delay relative to track metadata offset.
    public var minAcousticDelaySeconds: TimeInterval
    /// Maximum residual acoustic delay relative to track metadata offset.
    public var maxAcousticDelaySeconds: TimeInterval
    /// Minimum GCC-PHAT peak-to-sidelobe ratio required to treat echo as present.
    public var minCouplingPSR: Float
    /// Frequency-domain NLMS step size.
    public var stepSize: Float
    /// Residual echo suppressor minimum gain floor during pure far-end echo.
    public var minGain: Float
    /// Enable the Wiener residual echo post-filter after linear cancellation.
    public var enablePostFilter: Bool
    /// Segment length for periodic delay re-estimation on long recordings (handles USB clock drift).
    public var driftSegmentSeconds: TimeInterval

    public init(
        blockSize: Int = 256,
        partitions: Int = 12,
        preDelaySamples: Int = 128,
        minAcousticDelaySeconds: TimeInterval = -0.15,
        maxAcousticDelaySeconds: TimeInterval = 0.50,
        minCouplingPSR: Float = 6.5,
        stepSize: Float = 0.85,
        minGain: Float = 0.005,
        enablePostFilter: Bool = true,
        driftSegmentSeconds: TimeInterval = 120
    ) {
        self.blockSize = blockSize
        self.partitions = partitions
        self.preDelaySamples = preDelaySamples
        self.minAcousticDelaySeconds = minAcousticDelaySeconds
        self.maxAcousticDelaySeconds = maxAcousticDelaySeconds
        self.minCouplingPSR = minCouplingPSR
        self.stepSize = stepSize
        self.minGain = minGain
        self.enablePostFilter = enablePostFilter
        self.driftSegmentSeconds = driftSegmentSeconds
    }

    public static let `default` = EchoCancellationConfig()
}

public struct EchoCancellationResult: Sendable {
    public var samples: [Float]
    public var echoDetected: Bool
    public var estimatedDelaySeconds: TimeInterval
    public var couplingPSR: Float
    public var inputRMS: Float
    public var outputRMS: Float
    public var erleDB: Float

    public init(
        samples: [Float],
        echoDetected: Bool,
        estimatedDelaySeconds: TimeInterval,
        couplingPSR: Float,
        inputRMS: Float,
        outputRMS: Float,
        erleDB: Float
    ) {
        self.samples = samples
        self.echoDetected = echoDetected
        self.estimatedDelaySeconds = estimatedDelaySeconds
        self.couplingPSR = couplingPSR
        self.inputRMS = inputRMS
        self.outputRMS = outputRMS
        self.erleDB = erleDB
    }
}

struct EchoDelayEstimate: Sendable, Equatable {
    var lagSamples: Int
    var residualDelaySamples: Int
    var psr: Float
    var detected: Bool
}

/// Reference-based Acoustic Echo Canceller using `system.wav` (or live system audio)
/// as the far-end reference signal.
///
/// Pipeline:
/// 1. Multi-window GCC-PHAT delay & acoustic coupling detector. If no coupling is
///    detected (e.g. headphones), returns the microphone audio unmodified.
/// 2. Partitioned Block Frequency-Domain Adaptive Filter (PBFDAF / MDF) with
///    error-normalized step size for inherent double-talk protection and warm start.
/// 3. Overlap-add STFT Wiener Residual Echo Suppressor (RES) to attenuate nonlinear
///    speaker distortion and late room reverberation while preserving near-end speech.
public enum AcousticEchoCanceller {
    public static func cancelEcho(
        mic: [Float],
        reference: [Float],
        micOffsetSeconds: TimeInterval = 0,
        referenceOffsetSeconds: TimeInterval = 0,
        sampleRate: Double = Double(ASRModelInfo.sampleRate),
        config: EchoCancellationConfig = .default
    ) -> EchoCancellationResult {
        guard !mic.isEmpty, !reference.isEmpty, sampleRate > 0 else {
            let rms = signalRMS(mic)
            return EchoCancellationResult(
                samples: mic,
                echoDetected: false,
                estimatedDelaySeconds: 0,
                couplingPSR: 0,
                inputRMS: rms,
                outputRMS: rms,
                erleDB: 0
            )
        }

        let inputRMS = signalRMS(mic)
        let refRMS = signalRMS(reference)
        guard inputRMS >= 1e-5, refRMS >= 1e-4 else {
            return EchoCancellationResult(
                samples: mic,
                echoDetected: false,
                estimatedDelaySeconds: 0,
                couplingPSR: 0,
                inputRMS: inputRMS,
                outputRMS: inputRMS,
                erleDB: 0
            )
        }

        let baseLag = Int(((referenceOffsetSeconds - micOffsetSeconds) * sampleRate).rounded())
        let estimate = estimateDelay(
            mic: mic,
            reference: reference,
            baseLag: baseLag,
            sampleRate: sampleRate,
            config: config
        )

        guard estimate.detected else {
            return EchoCancellationResult(
                samples: mic,
                echoDetected: false,
                estimatedDelaySeconds: Double(estimate.residualDelaySamples) / sampleRate,
                couplingPSR: estimate.psr,
                inputRMS: inputRMS,
                outputRMS: inputRMS,
                erleDB: 0
            )
        }

        let blockSize = max(64, nextPowerOfTwo(config.blockSize))
        let partitions = max(2, config.partitions)
        let preDelay = min(max(0, config.preDelaySamples), blockSize)
        var alignedLag = estimate.lagSamples - preDelay

        var filter = PartitionedBlockNLMS(
            blockSize: blockSize,
            partitions: partitions,
            stepSize: config.stepSize
        )

        // Warm up filter weights on the first active far-end region so the very first
        // words of the recording don't suffer initial adaptation leak.
        let warmupStart = findWarmupStart(
            reference: reference,
            alignedLag: alignedLag,
            micCount: mic.count,
            blockSize: blockSize
        )
        let warmupBlocks = min(150, max(0, (mic.count - warmupStart) / blockSize))
        if warmupBlocks > 0 {
            var dBlock = [Float](repeating: 0, count: blockSize)
            var xBlock = [Float](repeating: 0, count: blockSize)
            var yScratch = [Float](repeating: 0, count: blockSize)
            var eScratch = [Float](repeating: 0, count: blockSize)
            for b in 0..<warmupBlocks {
                let micIdx = warmupStart + b * blockSize
                fillBlock(&dBlock, from: mic, start: micIdx)
                fillBlock(&xBlock, from: reference, start: micIdx - alignedLag)
                filter.processBlock(
                    mic: dBlock,
                    reference: xBlock,
                    echoEstimateOut: &yScratch,
                    errorOut: &eScratch,
                    constrainAll: true
                )
            }
            filter.resetReferenceHistory()
        }

        var postFilter = config.enablePostFilter
            ? ResidualEchoSuppressor(blockSize: blockSize, sampleRate: sampleRate, minGain: config.minGain)
            : nil

        let totalBlocks = (mic.count + blockSize - 1) / blockSize
        let driftCheckIntervalBlocks = config.driftSegmentSeconds > 0
            ? max(1, Int((config.driftSegmentSeconds * sampleRate / Double(blockSize)).rounded()))
            : Int.max

        var output = [Float]()
        output.reserveCapacity(mic.count + blockSize)

        var dBlock = [Float](repeating: 0, count: blockSize)
        var xBlock = [Float](repeating: 0, count: blockSize)
        var yHat = [Float](repeating: 0, count: blockSize)
        var linearError = [Float](repeating: 0, count: blockSize)
        var processedBlock = [Float](repeating: 0, count: blockSize)

        var activeInputEnergy: Double = 0
        var activeOutputEnergy: Double = 0

        for blockIndex in 0..<totalBlocks {
            let micStart = blockIndex * blockSize

            // Periodic delay re-estimation on long recordings to absorb USB clock drift.
            if blockIndex > 0, blockIndex % driftCheckIntervalBlocks == 0 {
                let windowLen = min(mic.count - micStart, Int(30 * sampleRate))
                if windowLen >= Int(4 * sampleRate) {
                    let subMic = Array(mic[micStart..<(micStart + windowLen)])
                    let subBaseLag = alignedLag + preDelay
                    let refSliceStart = max(0, micStart - subBaseLag - Int(0.6 * sampleRate))
                    let refSliceEnd = min(reference.count, micStart + windowLen - subBaseLag + Int(0.3 * sampleRate))
                    if refSliceEnd - refSliceStart >= Int(2 * sampleRate) {
                        let subRef = Array(reference[refSliceStart..<refSliceEnd])
                        let localBaseLag = (micStart - subBaseLag) - refSliceStart
                        // mic[k] corresponds to reference[micStart + k - subBaseLag]
                        // = subRef[(micStart - refSliceStart) + k - subBaseLag] = subRef[k + localBaseLag]
                        // So subBaseLag_local = -localBaseLag.
                        let localEst = estimateDelay(
                            mic: subMic,
                            reference: subRef,
                            baseLag: -localBaseLag,
                            sampleRate: sampleRate,
                            config: config
                        )
                        if localEst.detected, abs(localEst.residualDelaySamples) > preDelay / 2 {
                            alignedLag += localEst.residualDelaySamples
                            filter.resetWeightsAndHistory()
                        }
                    }
                }
            }

            fillBlock(&dBlock, from: mic, start: micStart)
            fillBlock(&xBlock, from: reference, start: micStart - alignedLag)

            filter.processBlock(
                mic: dBlock,
                reference: xBlock,
                echoEstimateOut: &yHat,
                errorOut: &linearError,
                constrainAll: blockIndex < 40
            )

            let finalBlock: [Float]
            if postFilter != nil {
                postFilter!.processBlock(
                    mic: dBlock,
                    echoEstimate: yHat,
                    linearError: linearError,
                    output: &processedBlock
                )
                // First block from 50% overlap-add is the leading half-window (zeros); skip it
                // so timestamps remain sample-aligned.
                if blockIndex > 0 {
                    output.append(contentsOf: processedBlock)
                }
                finalBlock = processedBlock
            } else {
                output.append(contentsOf: linearError)
                finalBlock = linearError
            }

            let refBlockEnergy = blockEnergy(xBlock)
            if refBlockEnergy > 1e-5 * Double(blockSize) {
                activeInputEnergy += blockEnergy(dBlock)
                activeOutputEnergy += blockEnergy(finalBlock)
            }
        }

        // Flush the final overlap-add block so output length matches mic.count exactly.
        if postFilter != nil {
            let zeros = [Float](repeating: 0, count: blockSize)
            postFilter!.processBlock(
                mic: zeros,
                echoEstimate: zeros,
                linearError: zeros,
                output: &processedBlock
            )
            output.append(contentsOf: processedBlock)
        }

        if output.count > mic.count {
            output.removeSubrange(mic.count..<output.count)
        } else if output.count < mic.count {
            output.append(contentsOf: repeatElement(0, count: mic.count - output.count))
        }

        // Sanitize any non-finite values and clamp to [-1, 1].
        for i in 0..<output.count {
            let v = output[i]
            output[i] = v.isFinite ? max(-1, min(1, v)) : 0
        }

        let outputRMS = signalRMS(output)
        let erleDB: Float
        if activeInputEnergy > 1e-10 {
            let ratio = activeInputEnergy / max(activeOutputEnergy, 1e-12)
            erleDB = Float(10.0 * log10(max(ratio, 1e-6)))
        } else {
            erleDB = 0
        }

        return EchoCancellationResult(
            samples: output,
            echoDetected: true,
            estimatedDelaySeconds: Double(estimate.residualDelaySamples) / sampleRate,
            couplingPSR: estimate.psr,
            inputRMS: inputRMS,
            outputRMS: outputRMS,
            erleDB: erleDB
        )
    }

    /// Multi-window GCC-PHAT delay and acoustic coupling estimator.
    static func estimateDelay(
        mic: [Float],
        reference: [Float],
        baseLag: Int,
        sampleRate: Double,
        config: EchoCancellationConfig = .default
    ) -> EchoDelayEstimate {
        let minDelaySamples = Int((config.minAcousticDelaySeconds * sampleRate).rounded())
        let maxDelaySamples = Int((config.maxAcousticDelaySeconds * sampleRate).rounded())

        // Choose an FFT window large enough to hold the full search span without wrap-around.
        let requiredSpan = max(2048, (abs(minDelaySamples) + abs(maxDelaySamples)) * 2)
        let fftSize = min(16_384, max(4_096, nextPowerOfTwo(requiredSpan)))
        let hop = fftSize / 2
        let bins = fftSize / 2 + 1

        let overlapStart = max(0, baseLag)
        let overlapEnd = min(mic.count, reference.count + baseLag)
        let overlapLength = overlapEnd - overlapStart
        guard overlapLength >= 1024 else {
            return EchoDelayEstimate(
                lagSamples: baseLag,
                residualDelaySamples: 0,
                psr: 0,
                detected: false
            )
        }

        // Scan for windows where both reference and mic have meaningful energy.
        var candidateStarts: [Int] = []
        if overlapLength <= fftSize {
            if windowRMS(reference, start: overlapStart - baseLag, count: overlapLength) >= 0.003,
               windowRMS(mic, start: overlapStart, count: overlapLength) >= 0.0004 {
                candidateStarts.append(overlapStart)
            }
        } else {
            var pos = overlapStart
            while pos + fftSize <= overlapEnd {
                let refRMS = windowRMS(reference, start: pos - baseLag, count: fftSize)
                if refRMS >= 0.003 {
                    let micRMS = windowRMS(mic, start: pos, count: fftSize)
                    if micRMS >= 0.0004 {
                        candidateStarts.append(pos)
                    }
                }
                pos += hop
            }
            if candidateStarts.isEmpty {
                let tailStart = overlapEnd - fftSize
                if tailStart > overlapStart,
                   windowRMS(reference, start: tailStart - baseLag, count: fftSize) >= 0.003,
                   windowRMS(mic, start: tailStart, count: fftSize) >= 0.0004 {
                    candidateStarts.append(tailStart)
                }
            }
        }

        guard !candidateStarts.isEmpty else {
            return EchoDelayEstimate(
                lagSamples: baseLag,
                residualDelaySamples: 0,
                psr: 0,
                detected: false
            )
        }

        // Cap to 48 evenly distributed active windows across the full recording so GCC-PHAT
        // runs in bounded time (~15 ms) while still catching mid-call headphone removal.
        let maxWindows = 48
        let selectedStarts: [Int]
        if candidateStarts.count <= maxWindows {
            selectedStarts = candidateStarts
        } else {
            var sampled: [Int] = []
            sampled.reserveCapacity(maxWindows)
            let stride = Double(candidateStarts.count - 1) / Double(maxWindows - 1)
            for i in 0..<maxWindows {
                sampled.append(candidateStarts[Int((Double(i) * stride).rounded())])
            }
            selectedStarts = sampled
        }

        let fft = RealFFT(size: fftSize)
        var hann = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&hann, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))

        // Restrict GCC-PHAT to the speech band where speakers & mics have strong coupling.
        let minBin = max(1, Int((120.0 * Double(fftSize) / sampleRate).rounded()))
        let maxBin = min(bins - 2, Int((6_800.0 * Double(fftSize) / sampleRate).rounded()))

        var micWin = [Float](repeating: 0, count: fftSize)
        var refWin = [Float](repeating: 0, count: fftSize)
        var micR = [Float](repeating: 0, count: bins)
        var micI = [Float](repeating: 0, count: bins)
        var refR = [Float](repeating: 0, count: bins)
        var refI = [Float](repeating: 0, count: bins)
        var crossR = [Float](repeating: 0, count: bins)
        var crossI = [Float](repeating: 0, count: bins)
        var mag = [Float](repeating: 0, count: bins)
        var accR = [Float](repeating: 0, count: bins)
        var accI = [Float](repeating: 0, count: bins)

        for start in selectedStarts {
            fillBlock(&micWin, from: mic, start: start)
            fillBlock(&refWin, from: reference, start: start - baseLag)
            vDSP_vmul(micWin, 1, hann, 1, &micWin, 1, vDSP_Length(fftSize))
            vDSP_vmul(refWin, 1, hann, 1, &refWin, 1, vDSP_Length(fftSize))

            fft.forward(micWin, realOut: &micR, imagOut: &micI)
            fft.forward(refWin, realOut: &refR, imagOut: &refI)

            // Cross-spectrum S_dx = D * conj(X):
            // Re = dR * xR + dI * xI, Im = dI * xR - dR * xI.
            var magSum: Float = 0
            let bandCount = max(1, maxBin - minBin + 1)
            for k in minBin...maxBin {
                let cr = micR[k] * refR[k] + micI[k] * refI[k]
                let ci = micI[k] * refR[k] - micR[k] * refI[k]
                crossR[k] = cr
                crossI[k] = ci
                let m = hypotf(cr, ci)
                mag[k] = m
                magSum += m
            }

            let eps = 0.05 * (magSum / Float(bandCount)) + 1e-10
            for k in minBin...maxBin {
                let inv = 1.0 / (mag[k] + eps)
                accR[k] += crossR[k] * inv
                accI[k] += crossI[k] * inv
            }
        }

        var corr = [Float](repeating: 0, count: fftSize)
        fft.inverse(real: accR, imag: accI, timeOut: &corr)

        let clampedMin = max(-(fftSize / 2) + 1, minDelaySamples)
        let clampedMax = min(fftSize / 2 - 1, maxDelaySamples)
        guard clampedMin <= clampedMax else {
            return EchoDelayEstimate(
                lagSamples: baseLag,
                residualDelaySamples: 0,
                psr: 0,
                detected: false
            )
        }

        // Peak search uses abs() so inverted-polarity speaker/mic paths are detected too.
        var bestTau = 0
        var bestAbs: Float = -1
        for tau in clampedMin...clampedMax {
            let idx = tau >= 0 ? tau : fftSize + tau
            let value = abs(corr[idx])
            if value > bestAbs {
                bestAbs = value
                bestTau = tau
            }
        }

        // Compute sidelobe standard deviation outside a ±5 ms exclusion zone around the peak.
        let exclusion = max(32, Int((0.005 * sampleRate).rounded()))
        var sumSq: Double = 0
        var sumVal: Double = 0
        var count = 0
        for tau in clampedMin...clampedMax {
            if abs(tau - bestTau) <= exclusion { continue }
            let idx = tau >= 0 ? tau : fftSize + tau
            let v = Double(corr[idx])
            sumVal += v
            sumSq += v * v
            count += 1
        }

        let psr: Float
        if count > 16 {
            let mean = sumVal / Double(count)
            let variance = max(0, sumSq / Double(count) - mean * mean)
            let std = sqrt(variance)
            psr = std > 1e-12 ? Float((Double(bestAbs) - abs(mean)) / std) : 0
        } else {
            psr = 0
        }

        let detected = psr >= config.minCouplingPSR && bestAbs > 1e-6
        return EchoDelayEstimate(
            lagSamples: baseLag + bestTau,
            residualDelaySamples: bestTau,
            psr: psr,
            detected: detected
        )
    }

    private static func findWarmupStart(
        reference: [Float],
        alignedLag: Int,
        micCount: Int,
        blockSize: Int
    ) -> Int {
        let step = blockSize * 4
        var pos = max(0, alignedLag)
        while pos + blockSize <= micCount {
            if windowRMS(reference, start: pos - alignedLag, count: step) >= 0.005 {
                return pos
            }
            pos += step
        }
        return 0
    }

    private static func fillBlock(_ dst: inout [Float], from src: [Float], start: Int) {
        let count = dst.count
        let srcCount = src.count
        if start >= 0 && start + count <= srcCount {
            src.withUnsafeBufferPointer { s in
                dst.withUnsafeMutableBufferPointer { d in
                    guard let sb = s.baseAddress, let db = d.baseAddress else { return }
                    db.update(from: sb.advanced(by: start), count: count)
                }
            }
            return
        }
        for i in 0..<count {
            let idx = start + i
            dst[i] = (idx >= 0 && idx < srcCount) ? src[idx] : 0
        }
    }

    private static func signalRMS(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var result: Float = 0
        vDSP_rmsqv(samples, 1, &result, vDSP_Length(samples.count))
        return result.isFinite ? result : 0
    }

    private static func windowRMS(_ samples: [Float], start: Int, count: Int) -> Float {
        let lo = max(0, start)
        let hi = min(samples.count, start + count)
        let len = hi - lo
        guard len > 0 else { return 0 }
        var result: Float = 0
        samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            vDSP_rmsqv(base.advanced(by: lo), 1, &result, vDSP_Length(len))
        }
        return result.isFinite ? result : 0
    }

    private static func blockEnergy(_ block: [Float]) -> Double {
        var sumSq: Float = 0
        vDSP_svesq(block, 1, &sumSq, vDSP_Length(block.count))
        return Double(sumSq)
    }

    private static func nextPowerOfTwo(_ n: Int) -> Int {
        guard n > 1 else { return 1 }
        var value = 1
        while value < n {
            value <<= 1
        }
        return value
    }
}

// MARK: - Partitioned Block Frequency-Domain Adaptive Filter (PBFDAF / MDF)

private struct PartitionedBlockNLMS {
    let blockSize: Int
    let fftSize: Int
    let bins: Int
    let partitions: Int
    let stepSize: Float

    private let fft: RealFFT
    private var prevRefBlock: [Float]
    private var refTime: [Float]
    private var errTime: [Float]
    private var yTime: [Float]
    private var wTime: [Float]

    private var xRingR: [[Float]]
    private var xRingI: [[Float]]
    private var ringHead: Int = 0

    private var wR: [[Float]]
    private var wI: [[Float]]

    private var ySpecR: [Float]
    private var ySpecI: [Float]
    private var eSpecR: [Float]
    private var eSpecI: [Float]
    private var scaledER: [Float]
    private var scaledEI: [Float]

    private var instXPower: [Float]
    private var smoothXPower: [Float]
    private var smoothEPower: [Float]
    private var constrainCursor: Int = 0

    init(blockSize: Int, partitions: Int, stepSize: Float) {
        self.blockSize = blockSize
        self.fftSize = blockSize * 2
        self.bins = blockSize + 1
        self.partitions = partitions
        self.stepSize = stepSize
        self.fft = RealFFT(size: blockSize * 2)

        self.prevRefBlock = [Float](repeating: 0, count: blockSize)
        self.refTime = [Float](repeating: 0, count: blockSize * 2)
        self.errTime = [Float](repeating: 0, count: blockSize * 2)
        self.yTime = [Float](repeating: 0, count: blockSize * 2)
        self.wTime = [Float](repeating: 0, count: blockSize * 2)

        let zeroBin = [Float](repeating: 0, count: blockSize + 1)
        self.xRingR = Array(repeating: zeroBin, count: partitions)
        self.xRingI = Array(repeating: zeroBin, count: partitions)
        self.wR = Array(repeating: zeroBin, count: partitions)
        self.wI = Array(repeating: zeroBin, count: partitions)

        self.ySpecR = zeroBin
        self.ySpecI = zeroBin
        self.eSpecR = zeroBin
        self.eSpecI = zeroBin
        self.scaledER = zeroBin
        self.scaledEI = zeroBin
        self.instXPower = zeroBin
        self.smoothXPower = [Float](repeating: 1e-4, count: blockSize + 1)
        self.smoothEPower = [Float](repeating: 1e-4, count: blockSize + 1)
    }

    mutating func resetReferenceHistory() {
        for i in 0..<blockSize { prevRefBlock[i] = 0 }
        for p in 0..<partitions {
            for k in 0..<bins {
                xRingR[p][k] = 0
                xRingI[p][k] = 0
            }
        }
        ringHead = 0
    }

    mutating func resetWeightsAndHistory() {
        resetReferenceHistory()
        for p in 0..<partitions {
            for k in 0..<bins {
                wR[p][k] = 0
                wI[p][k] = 0
            }
        }
        for k in 0..<bins {
            smoothXPower[k] = 1e-4
            smoothEPower[k] = 1e-4
        }
    }

    mutating func processBlock(
        mic: [Float],
        reference: [Float],
        echoEstimateOut: inout [Float],
        errorOut: inout [Float],
        constrainAll: Bool
    ) {
        let m = blockSize

        // 1. Overlap-save reference buffer [prevRef, currentRef] -> FFT into ring.
        for i in 0..<m {
            refTime[i] = prevRefBlock[i]
            refTime[m + i] = reference[i]
            prevRefBlock[i] = reference[i]
        }

        ringHead = (ringHead + partitions - 1) % partitions
        fft.forward(refTime, realOut: &xRingR[ringHead], imagOut: &xRingI[ringHead])

        // 2. Compute linear echo spectrum Y = sum_p X_p * W_p.
        let nBins = bins
        ySpecR.withUnsafeMutableBufferPointer { yr in
            ySpecI.withUnsafeMutableBufferPointer { yi in
                for k in 0..<nBins {
                    yr[k] = 0
                    yi[k] = 0
                }
                for p in 0..<partitions {
                    let idx = (ringHead + p) % partitions
                    xRingR[idx].withUnsafeBufferPointer { xr in
                        xRingI[idx].withUnsafeBufferPointer { xi in
                            wR[p].withUnsafeBufferPointer { wr in
                                wI[p].withUnsafeBufferPointer { wi in
                                    for k in 0..<nBins {
                                        yr[k] += xr[k] * wr[k] - xi[k] * wi[k]
                                        yi[k] += xr[k] * wi[k] + xi[k] * wr[k]
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        fft.inverse(real: ySpecR, imag: ySpecI, timeOut: &yTime)

        // 3. Extract valid second half (overlap-save) and compute error e = d - yHat.
        var dEnergy: Float = 0
        var eEnergy: Float = 0
        var yEnergy: Float = 0
        for i in 0..<m {
            let d = mic[i]
            let y = yTime[m + i]
            let e = d - y
            echoEstimateOut[i] = y
            errorOut[i] = e
            dEnergy += d * d
            eEnergy += e * e
            yEnergy += y * y
        }

        // Divergence guard: only intervene on genuine numerical blow-up (non-finite or >4x full-scale),
        // never on normal syllable onsets where `x` leads `d` across a silent pause.
        if !eEnergy.isFinite || !yEnergy.isFinite || yEnergy > 16.0 * Float(m) {
            resetWeightsAndHistory()
            for i in 0..<m {
                echoEstimateOut[i] = 0
                errorOut[i] = mic[i]
            }
            return
        }

        // 4. Compute far-end active energy across all partitions; freeze during far-end silence.
        var totalXPower: Float = 0
        instXPower.withUnsafeMutableBufferPointer { ix in
            for k in 0..<nBins { ix[k] = 0 }
            for p in 0..<partitions {
                let idx = (ringHead + p) % partitions
                xRingR[idx].withUnsafeBufferPointer { xr in
                    xRingI[idx].withUnsafeBufferPointer { xi in
                        for k in 0..<nBins {
                            ix[k] += xr[k] * xr[k] + xi[k] * xi[k]
                        }
                    }
                }
            }
            smoothXPower.withUnsafeMutableBufferPointer { sx in
                for k in 0..<nBins {
                    let v = ix[k]
                    sx[k] = 0.85 * sx[k] + 0.15 * v
                    totalXPower += v
                }
            }
        }

        let avgXPower = totalXPower / Float(nBins * partitions)
        guard avgXPower > 1e-5 else { return }

        // 5. Zero-padded error FFT.
        for i in 0..<m {
            errTime[i] = 0
            errTime[m + i] = errorOut[i]
        }
        fft.forward(errTime, realOut: &eSpecR, imagOut: &eSpecI)

        // 6. Error-normalized NLMS update:
        //    Taking max(smoothXPower, instXPower) guarantees the normalized step size never
        //    exceeds `stepSize` on sudden speech onsets or initial frames.
        //    Including max(smoothEPower, instE) immediately slows adaptation during double-talk.
        let pScale = Float(partitions) * 1.2
        let powerFloor = max(1e-4, 0.005 * avgXPower * Float(partitions))
        let leakage: Float = 1.0 - 1e-5

        for k in 0..<nBins {
            let er = eSpecR[k]
            let ei = eSpecI[k]
            let instE = er * er + ei * ei
            smoothEPower[k] = 0.7 * smoothEPower[k] + 0.3 * instE
            let xNorm = max(smoothXPower[k], instXPower[k])
            let eNorm = max(smoothEPower[k], instE)
            let mu = stepSize / (xNorm + pScale * eNorm + powerFloor)
            scaledER[k] = mu * er
            scaledEI[k] = mu * ei
        }

        scaledER.withUnsafeBufferPointer { ser in
            scaledEI.withUnsafeBufferPointer { sei in
                for p in 0..<partitions {
                    let idx = (ringHead + p) % partitions
                    xRingR[idx].withUnsafeBufferPointer { xr in
                        xRingI[idx].withUnsafeBufferPointer { xi in
                            wR[p].withUnsafeMutableBufferPointer { wr in
                                wI[p].withUnsafeMutableBufferPointer { wi in
                                    for k in 0..<nBins {
                                        let r = xr[k]
                                        let i = xi[k]
                                        let er = ser[k]
                                        let ei = sei[k]
                                        wr[k] = wr[k] * leakage + (r * er + i * ei)
                                        wi[k] = wi[k] * leakage + (r * ei - i * er)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // 7. Gradient constraint: project W_p back to causal length M in time domain.
        if constrainAll {
            for p in 0..<partitions {
                constrainPartition(p)
            }
        } else {
            let perBlock = min(partitions, 4)
            for _ in 0..<perBlock {
                constrainPartition(constrainCursor)
                constrainCursor = (constrainCursor + 1) % partitions
            }
        }
    }

    private mutating func constrainPartition(_ p: Int) {
        fft.inverse(real: wR[p], imag: wI[p], timeOut: &wTime)
        for i in blockSize..<fftSize {
            wTime[i] = 0
        }
        fft.forward(wTime, realOut: &wR[p], imagOut: &wI[p])
    }
}

// MARK: - Residual Echo Suppressor (STFT Wiener Post-Filter)

private struct ResidualEchoSuppressor {
    let blockSize: Int
    let fftSize: Int
    let bins: Int
    let minGain: Float
    let speechMinBin: Int
    let speechMaxBin: Int

    private let fft: RealFFT
    private let window: [Float]

    private var prevMic: [Float]
    private var prevEcho: [Float]
    private var prevError: [Float]
    private var overlapOut: [Float]

    private var frameBuf: [Float]
    private var micR: [Float]
    private var micI: [Float]
    private var echoR: [Float]
    private var echoI: [Float]
    private var errR: [Float]
    private var errI: [Float]

    private var smoothPd: [Float]
    private var smoothPy: [Float]
    private var smoothPe: [Float]
    private var tailPy: [Float]
    private var gainRaw: [Float]
    private var gainSmooth: [Float]
    private var synthTime: [Float]

    private var residualRatio: Float = 0.25

    init(blockSize: Int, sampleRate: Double, minGain: Float) {
        self.blockSize = blockSize
        self.fftSize = blockSize * 2
        self.bins = blockSize + 1
        self.minGain = min(max(minGain, 0.001), 0.5)
        self.speechMinBin = max(1, Int((150.0 * Double(blockSize * 2) / sampleRate).rounded()))
        self.speechMaxBin = min(blockSize - 1, Int((6_000.0 * Double(blockSize * 2) / sampleRate).rounded()))
        self.fft = RealFFT(size: blockSize * 2)

        // Sine analysis/synthesis window satisfies w[n]^2 + w[n + M]^2 == 1 identically.
        var win = [Float](repeating: 0, count: blockSize * 2)
        let denom = Double(blockSize * 2)
        for n in 0..<(blockSize * 2) {
            win[n] = Float(sin(Double.pi * (Double(n) + 0.5) / denom))
        }
        self.window = win

        let zeroBlock = [Float](repeating: 0, count: blockSize)
        let zeroFrame = [Float](repeating: 0, count: blockSize * 2)
        let zeroBins = [Float](repeating: 0, count: blockSize + 1)

        self.prevMic = zeroBlock
        self.prevEcho = zeroBlock
        self.prevError = zeroBlock
        self.overlapOut = zeroBlock
        self.frameBuf = zeroFrame
        self.synthTime = zeroFrame

        self.micR = zeroBins
        self.micI = zeroBins
        self.echoR = zeroBins
        self.echoI = zeroBins
        self.errR = zeroBins
        self.errI = zeroBins
        self.smoothPd = zeroBins
        self.smoothPy = zeroBins
        self.smoothPe = zeroBins
        self.tailPy = zeroBins
        self.gainRaw = [Float](repeating: 1, count: blockSize + 1)
        self.gainSmooth = [Float](repeating: 1, count: blockSize + 1)
    }

    mutating func processBlock(
        mic: [Float],
        echoEstimate: [Float],
        linearError: [Float],
        output: inout [Float]
    ) {
        let m = blockSize

        // Analyze mic, echoEstimate, and linearError with sine window.
        Self.windowedFFT(
            fft: fft,
            window: window,
            frameBuf: &frameBuf,
            prev: prevMic,
            curr: mic,
            realOut: &micR,
            imagOut: &micI
        )
        Self.windowedFFT(
            fft: fft,
            window: window,
            frameBuf: &frameBuf,
            prev: prevEcho,
            curr: echoEstimate,
            realOut: &echoR,
            imagOut: &echoI
        )
        Self.windowedFFT(
            fft: fft,
            window: window,
            frameBuf: &frameBuf,
            prev: prevError,
            curr: linearError,
            realOut: &errR,
            imagOut: &errI
        )

        prevMic = mic
        prevEcho = echoEstimate
        prevError = linearError

        var sumD: Float = 0
        var sumY: Float = 0
        var sumE: Float = 0
        var sumTail: Float = 0

        for k in 0..<bins {
            let pd = micR[k] * micR[k] + micI[k] * micI[k]
            let py = echoR[k] * echoR[k] + echoI[k] * echoI[k]
            let pe = errR[k] * errR[k] + errI[k] * errI[k]

            smoothPd[k] = 0.45 * smoothPd[k] + 0.55 * pd
            smoothPy[k] = 0.45 * smoothPy[k] + 0.55 * py
            smoothPe[k] = 0.45 * smoothPe[k] + 0.55 * pe
            tailPy[k] = max(smoothPy[k], 0.72 * tailPy[k])

            if k >= speechMinBin && k <= speechMaxBin {
                sumD += smoothPd[k]
                sumY += smoothPy[k]
                sumE += smoothPe[k]
                sumTail += tailPy[k]
            }
        }

        // Update residual-to-echo ratio asymmetrically during clear echo-only frames.
        if sumY > 1e-5 && sumE < 0.85 * sumD {
            let instRatio = min(max(sumE / max(sumY, 1e-9), 0.05), 1.5)
            if instRatio < residualRatio {
                residualRatio = 0.85 * residualRatio + 0.15 * instRatio
            } else {
                residualRatio = 0.98 * residualRatio + 0.02 * instRatio
            }
        }

        let effectiveRatio = max(residualRatio, 0.14)
        let expectedResidual = effectiveRatio * sumTail

        if sumTail < 1e-4 {
            // No active echo in this frame: transparent passthrough.
            for k in 0..<bins {
                gainSmooth[k] = 0.3 * gainSmooth[k] + 0.7
            }
        } else {
            // Soft near-end speech probability [0, 1].
            let excessRatio = sumE / (expectedResidual + 1e-9)
            let nearEndProb = min(max((excessRatio - 1.6) / 2.4, 0), 1)
            let oversub: Float = 3.6 - 2.6 * nearEndProb
            let floor: Float = minGain + (0.20 - minGain) * nearEndProb
            let bandBins = Float(max(1, speechMaxBin - speechMinBin + 1))
            let harmonicFloor: Float = (1.0 - nearEndProb) * 0.025 * (sumTail / bandBins)

            for k in 0..<bins {
                let resPower = oversub * effectiveRatio * tailPy[k] + harmonicFloor
                let g = max(0, smoothPe[k] - resPower) / (smoothPe[k] + 1e-10)
                gainRaw[k] = max(floor, min(1, g))
            }

            // Gentle 3-bin frequency smoothing + temporal smoothing prevents musical noise.
            for k in 0..<bins {
                let left = gainRaw[max(0, k - 1)]
                let center = gainRaw[k]
                let right = gainRaw[min(bins - 1, k + 1)]
                let freqSmoothed = 0.2 * left + 0.6 * center + 0.2 * right
                let attack: Float = freqSmoothed < gainSmooth[k] ? 0.75 : 0.45
                gainSmooth[k] = (1 - attack) * gainSmooth[k] + attack * freqSmoothed
            }
        }

        // Apply post-filter gain to linear error spectrum.
        for k in 0..<bins {
            let g = gainSmooth[k]
            errR[k] *= g
            errI[k] *= g
        }

        // Inverse FFT + synthesis sine window + 50% overlap-add.
        fft.inverse(real: errR, imag: errI, timeOut: &synthTime)
        for i in 0..<m {
            output[i] = overlapOut[i] + synthTime[i] * window[i]
            overlapOut[i] = synthTime[m + i] * window[m + i]
        }
    }

    private static func windowedFFT(
        fft: RealFFT,
        window: [Float],
        frameBuf: inout [Float],
        prev: [Float],
        curr: [Float],
        realOut: inout [Float],
        imagOut: inout [Float]
    ) {
        let m = prev.count
        for i in 0..<m {
            frameBuf[i] = prev[i] * window[i]
            frameBuf[m + i] = curr[i] * window[m + i]
        }
        fft.forward(frameBuf, realOut: &realOut, imagOut: &imagOut)
    }
}

// MARK: - vDSP Real FFT Helper

/// Thin wrapper around Accelerate's `vDSP_fft_zrip` that unpacks DC and Nyquist
/// into standard length `N/2 + 1` real/imaginary arrays with standard DFT scaling.
final class RealFFT {
    let size: Int
    let halfSize: Int
    let bins: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private var scratchReal: [Float]
    private var scratchImag: [Float]

    init(size: Int) {
        precondition(size >= 4 && (size & (size - 1)) == 0, "FFT size must be a power of 2 >= 4")
        self.size = size
        self.halfSize = size / 2
        self.bins = size / 2 + 1
        self.log2n = vDSP_Length(round(log2(Double(size))))
        self.setup = vDSP_create_fftsetup(self.log2n, FFTRadix(kFFTRadix2))!
        self.scratchReal = [Float](repeating: 0, count: size / 2)
        self.scratchImag = [Float](repeating: 0, count: size / 2)
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
    }

    func forward(_ time: [Float], realOut: inout [Float], imagOut: inout [Float]) {
        let half = halfSize
        for i in 0..<half {
            scratchReal[i] = time[2 * i]
            scratchImag[i] = time[2 * i + 1]
        }

        scratchReal.withUnsafeMutableBufferPointer { rBuf in
            scratchImag.withUnsafeMutableBufferPointer { iBuf in
                var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
            }
        }

        // vDSP_fft_zrip scales forward output by 2 and packs Nyquist into imagp[0].
        realOut[0] = scratchReal[0] * 0.5
        imagOut[0] = 0
        realOut[half] = scratchImag[0] * 0.5
        imagOut[half] = 0
        for k in 1..<half {
            realOut[k] = scratchReal[k] * 0.5
            imagOut[k] = scratchImag[k] * 0.5
        }
    }

    func inverse(real: [Float], imag: [Float], timeOut: inout [Float]) {
        let half = halfSize
        scratchReal[0] = real[0]
        scratchImag[0] = real[half]
        for k in 1..<half {
            scratchReal[k] = real[k]
            scratchImag[k] = imag[k]
        }

        scratchReal.withUnsafeMutableBufferPointer { rBuf in
            scratchImag.withUnsafeMutableBufferPointer { iBuf in
                var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Inverse))
            }
        }

        let invN = 1.0 / Float(size)
        for i in 0..<half {
            timeOut[2 * i] = scratchReal[i] * invN
            timeOut[2 * i + 1] = scratchImag[i] * invN
        }
    }
}
