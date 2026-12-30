import AVFoundation
import CoreAudio
import Foundation

final class SystemAudioCapture: AudioCapturing, @unchecked Sendable {
    private static let ioQueueKey = DispatchSpecificKey<UInt8>()

    private let url: URL
    private let levelHandler: @Sendable (Float) -> Void
    private let interruptionHandler: @Sendable (String) -> Void
    private let samplesHandler: (@Sendable ([Float]) -> Void)?
    private let lock = NSLock()
    private let ioQueue: DispatchQueue

    private var tapID: AudioObjectID = 0
    private var aggregateDeviceID: AudioObjectID = 0
    private var ioProcID: AudioDeviceIOProcID?
    private var processor: SystemAudioSampleProcessor?
    private var writer: QueuedWAVWriter?
    private var firstHostTimeValue: UInt64?
    private var running = false
    private var sampleRateValue: Double = 0
    private var channelCountValue: Int = 0
    private var listenerBlock: AudioObjectPropertyListenerBlock?
    private var listenerAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    var firstHostTime: UInt64? {
        lock.lock()
        defer { lock.unlock() }
        return firstHostTimeValue
    }

    var frameCount: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return writer?.frameCount ?? 0
    }

    var sampleRate: Double {
        lock.lock()
        defer { lock.unlock() }
        return sampleRateValue
    }

    var channelCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return channelCountValue
    }

    init(
        url: URL,
        levelHandler: @escaping @Sendable (Float) -> Void,
        interruptionHandler: @escaping @Sendable (String) -> Void,
        samplesHandler: (@Sendable ([Float]) -> Void)? = nil
    ) {
        self.url = url
        self.levelHandler = levelHandler
        self.interruptionHandler = interruptionHandler
        self.samplesHandler = samplesHandler
        let queue = DispatchQueue(
            label: "com.nefelim584.MeetSummary.system-audio",
            qos: .userInitiated
        )
        queue.setSpecific(key: Self.ioQueueKey, value: 1)
        self.ioQueue = queue
    }

    func start() throws {
        lock.lock()
        guard !running else {
            lock.unlock()
            return
        }
        lock.unlock()

        do {
            try startInternal()
        } catch {
            cleanup()
            throw error
        }
    }

    private func startInternal() throws {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.isPrivate = true
        description.name = "MeetSummary System Audio"

        var tapID: AudioObjectID = 0
        let tapStatus = AudioHardwareCreateProcessTap(description, &tapID)
        guard tapStatus == 0, tapID != 0 else {
            throw AudioCaptureError.tapCreationFailed(tapStatus)
        }
        lock.lock()
        self.tapID = tapID
        lock.unlock()

        var tapAddress = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var tapUIDValue: Unmanaged<CFString>?
        var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let uidStatus = AudioObjectGetPropertyData(
            tapID,
            &tapAddress,
            0,
            nil,
            &uidSize,
            &tapUIDValue
        )
        guard uidStatus == 0, let tapUIDValue else {
            throw AudioCaptureError.tapUIDUnavailable(uidStatus)
        }
        let tapUID = tapUIDValue.takeRetainedValue() as String

        tapAddress.mSelector = kAudioTapPropertyFormat
        var tapFormat = AudioStreamBasicDescription()
        var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let formatStatus = AudioObjectGetPropertyData(
            tapID,
            &tapAddress,
            0,
            nil,
            &formatSize,
            &tapFormat
        )
        guard formatStatus == 0 else {
            throw AudioCaptureError.tapFormatUnavailable(formatStatus)
        }

        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MeetSummary System Audio",
            kAudioAggregateDeviceUIDKey: "com.nefelim584.MeetSummary.system.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID as String]],
        ]

        var aggregateDeviceID: AudioObjectID = 0
        let aggregateStatus = AudioHardwareCreateAggregateDevice(
            composition as CFDictionary,
            &aggregateDeviceID
        )
        guard aggregateStatus == 0, aggregateDeviceID != 0 else {
            throw AudioCaptureError.aggregateCreationFailed(aggregateStatus)
        }
        lock.lock()
        self.aggregateDeviceID = aggregateDeviceID
        lock.unlock()

        var streamAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var actualFormat = tapFormat
        var aggregateFormat = AudioStreamBasicDescription()
        var aggregateFormatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        if AudioObjectGetPropertyData(
            aggregateDeviceID,
            &streamAddress,
            0,
            nil,
            &aggregateFormatSize,
            &aggregateFormat
        ) == 0 {
            actualFormat = aggregateFormat
        }

        if actualFormat.mSampleRate != 48_000 {
            var desired = actualFormat
            desired.mSampleRate = 48_000
            let setStatus = AudioObjectSetPropertyData(
                aggregateDeviceID,
                &streamAddress,
                0,
                nil,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
                &desired
            )
            if setStatus == 0 {
                var refreshed = AudioStreamBasicDescription()
                var refreshedSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
                if AudioObjectGetPropertyData(
                    aggregateDeviceID,
                    &streamAddress,
                    0,
                    nil,
                    &refreshedSize,
                    &refreshed
                ) == 0 {
                    actualFormat = refreshed
                } else {
                    actualFormat = desired
                }
            }
        }

        let processor = try SystemAudioSampleProcessor(
            inputFormat: actualFormat,
            targetSampleRate: 48_000
        )
        let channels = processor.channelCount
        let writer = try QueuedWAVWriter(
            url: url,
            sampleRate: 48_000,
            channelCount: channels,
            label: "system"
        )
        lock.lock()
        self.writer = writer
        self.processor = processor
        self.sampleRateValue = 48_000
        self.channelCountValue = channels
        self.running = true
        lock.unlock()

        var ioProcID: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(
            &ioProcID,
            aggregateDeviceID,
            ioQueue
        ) { [weak self] now, inputData, inputTime, _, _ in
            self?.handleInput(inputData, now: now, inputTime: inputTime)
        }
        guard ioStatus == 0, let ioProcID else {
            throw AudioCaptureError.ioProcCreationFailed(ioStatus)
        }
        lock.lock()
        self.ioProcID = ioProcID
        lock.unlock()

        let startStatus = AudioDeviceStart(aggregateDeviceID, ioProcID)
        guard startStatus == 0 else {
            throw AudioCaptureError.deviceStartFailed(startStatus)
        }

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.interruptionHandler("The audio output device changed; recording was stopped.")
        }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            ioQueue,
            block
        ) == 0 {
            lock.lock()
            self.listenerBlock = block
            self.listenerAddress = address
            lock.unlock()
        }
    }

    func stop() {
        lock.lock()
        let tapID = self.tapID
        let aggregateDeviceID = self.aggregateDeviceID
        let ioProcID = self.ioProcID
        let listenerBlock = self.listenerBlock
        let listenerAddress = self.listenerAddress
        self.running = false
        self.ioProcID = nil
        self.listenerBlock = nil
        self.tapID = 0
        self.aggregateDeviceID = 0
        lock.unlock()

        if let listenerBlock {
            var address = listenerAddress
            _ = AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                ioQueue,
                listenerBlock
            )
        }
        if aggregateDeviceID != 0 {
            if let ioProcID {
                _ = AudioDeviceStop(aggregateDeviceID, ioProcID)
                _ = AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
            }
            _ = AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
        }
        if tapID != 0 {
            _ = AudioHardwareDestroyProcessTap(tapID)
        }
        // Drain any in-flight handleInput block before finish() closes the writer.
        if DispatchQueue.getSpecific(key: Self.ioQueueKey) == nil {
            ioQueue.sync {}
        }
    }

    func finish() throws {
        let writer = lock.withLock { self.writer }
        do {
            try writer?.finish()
        } catch let error as AudioCaptureError {
            throw error
        } catch {
            throw AudioCaptureError.captureFailed(error.localizedDescription)
        }
    }

    private func cleanup() {
        stop()
        let writer: QueuedWAVWriter? = lock.withLock {
            let current = self.writer
            self.writer = nil
            self.processor = nil
            self.sampleRateValue = 0
            self.channelCountValue = 0
            return current
        }
        try? writer?.finish()
    }

    private func handleInput(
        _ inputData: UnsafePointer<AudioBufferList>,
        now: UnsafePointer<AudioTimeStamp>,
        inputTime: UnsafePointer<AudioTimeStamp>
    ) {
        let state: (running: Bool, writer: QueuedWAVWriter?, processor: SystemAudioSampleProcessor?) = lock.withLock {
            (self.running, self.writer, self.processor)
        }
        guard state.running, let writer = state.writer, let processor = state.processor else { return }

        let hostTime = inputTime.pointee.mHostTime != 0
            ? inputTime.pointee.mHostTime
            : now.pointee.mHostTime
        if hostTime != 0 {
            setFirstHostTimeIfNeeded(hostTime)
        }

        do {
            guard let chunk = try processor.process(
                inputData,
                includeMonoFloat: samplesHandler != nil
            ) else {
                return
            }
            levelHandler(chunk.level)
            if let samplesHandler, let mono = chunk.monoFloat {
                samplesHandler(mono)
            }
            guard lock.withLock({ self.running }) else { return }
            writer.enqueue(chunk.pcm16, frameCount: chunk.frames)
        } catch {
            writer.recordExternalError(error)
        }
    }

    private func setFirstHostTimeIfNeeded(_ hostTime: UInt64) {
        lock.lock()
        if firstHostTimeValue == nil {
            firstHostTimeValue = hostTime
        }
        lock.unlock()
    }
}

struct ProcessedAudioChunk {
    let pcm16: [Int16]
    let frames: Int
    let level: Float
    let monoFloat: [Float]?
}

/// Converts Core Audio tap buffers (Float32 or Int16, interleaved or non-interleaved,
/// 1 or 2 channels, any supported PCM sample rate) into 48 kHz interleaved Int16 PCM
/// plus optional unquantized 48 kHz mono Float32 samples for live captions.
final class SystemAudioSampleProcessor {
    let inputFormat: AudioStreamBasicDescription
    let targetSampleRate: Double
    let channelCount: Int

    private let isFloat: Bool
    private let nonInterleaved: Bool
    private let bytesPerSample: Int
    private let floatInputFormat: AVAudioFormat?
    private let targetFloatFormat: AVAudioFormat?
    private let converter: AVAudioConverter?

    init(
        inputFormat: AudioStreamBasicDescription,
        targetSampleRate: Double = 48_000
    ) throws {
        guard inputFormat.mFormatID == kAudioFormatLinearPCM else {
            throw AudioCaptureError.unsupportedTapFormat(Self.describe(inputFormat))
        }
        guard inputFormat.mSampleRate >= 8_000, inputFormat.mSampleRate <= 384_000 else {
            throw AudioCaptureError.unsupportedTapFormat(Self.describe(inputFormat))
        }
        let channels = Int(inputFormat.mChannelsPerFrame)
        guard channels == 1 || channels == 2 else {
            throw AudioCaptureError.unsupportedTapFormat(Self.describe(inputFormat))
        }
        let bits = Int(inputFormat.mBitsPerChannel)
        let isFloat = (inputFormat.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        guard (isFloat && bits == 32) || (!isFloat && bits == 16) else {
            throw AudioCaptureError.unsupportedTapFormat(Self.describe(inputFormat))
        }

        self.inputFormat = inputFormat
        self.targetSampleRate = targetSampleRate
        self.channelCount = channels
        self.isFloat = isFloat
        self.nonInterleaved = (inputFormat.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        self.bytesPerSample = bits / 8

        if abs(inputFormat.mSampleRate - targetSampleRate) > 0.5 {
            guard
                let srcFloat = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: inputFormat.mSampleRate,
                    channels: AVAudioChannelCount(channels),
                    interleaved: false
                ),
                let dstFloat = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: targetSampleRate,
                    channels: AVAudioChannelCount(channels),
                    interleaved: false
                ),
                let converter = AVAudioConverter(from: srcFloat, to: dstFloat)
            else {
                throw AudioCaptureError.converterUnavailable
            }
            self.floatInputFormat = srcFloat
            self.targetFloatFormat = dstFloat
            self.converter = converter
        } else {
            self.floatInputFormat = nil
            self.targetFloatFormat = nil
            self.converter = nil
        }
    }

    func process(
        _ inputData: UnsafePointer<AudioBufferList>,
        includeMonoFloat: Bool
    ) throws -> ProcessedAudioChunk? {
        let buffers = UnsafeMutableAudioBufferListPointer(
            UnsafeMutablePointer(mutating: inputData)
        )
        guard !buffers.isEmpty, bytesPerSample > 0 else { return nil }

        let inputFrames: Int
        if nonInterleaved {
            inputFrames = Int(buffers[0].mDataByteSize) / bytesPerSample
        } else {
            inputFrames = Int(buffers[0].mDataByteSize) / (bytesPerSample * channelCount)
        }
        guard inputFrames > 0 else { return nil }

        // Extract into clean zero-initialized non-interleaved Float32 planes so short
        // channels stay zeroed and float samples never suffer Int16 round-trip loss.
        var planes = (0..<channelCount).map { _ in [Float](repeating: 0, count: inputFrames) }
        if isFloat {
            if nonInterleaved {
                for ch in 0..<channelCount {
                    guard ch < buffers.count, let data = buffers[ch].mData else { continue }
                    let samples = data.assumingMemoryBound(to: Float.self)
                    let count = min(inputFrames, Int(buffers[ch].mDataByteSize) / 4)
                    for idx in 0..<count {
                        planes[ch][idx] = samples[idx]
                    }
                }
            } else {
                guard let data = buffers[0].mData else { return nil }
                let samples = data.assumingMemoryBound(to: Float.self)
                for idx in 0..<inputFrames {
                    for ch in 0..<channelCount {
                        planes[ch][idx] = samples[idx * channelCount + ch]
                    }
                }
            }
        } else if nonInterleaved {
            for ch in 0..<channelCount {
                guard ch < buffers.count, let data = buffers[ch].mData else { continue }
                let samples = data.assumingMemoryBound(to: Int16.self)
                let count = min(inputFrames, Int(buffers[ch].mDataByteSize) / 2)
                for idx in 0..<count {
                    planes[ch][idx] = Float(samples[idx]) / 32_768
                }
            }
        } else {
            guard let data = buffers[0].mData else { return nil }
            let samples = data.assumingMemoryBound(to: Int16.self)
            for idx in 0..<inputFrames {
                for ch in 0..<channelCount {
                    planes[ch][idx] = Float(samples[idx * channelCount + ch]) / 32_768
                }
            }
        }

        let outputPlanes: [[Float]]
        let outputFrames: Int
        if let converter, let srcFormat = floatInputFormat, let dstFormat = targetFloatFormat {
            let resampled = try resample(
                planes: planes,
                inputFrames: inputFrames,
                converter: converter,
                sourceFormat: srcFormat,
                targetFormat: dstFormat
            )
            outputPlanes = resampled.planes
            outputFrames = resampled.frames
        } else {
            outputPlanes = planes
            outputFrames = inputFrames
        }

        guard outputFrames > 0 else { return nil }

        let sampleCount = outputFrames * channelCount
        var pcm = [Int16](repeating: 0, count: sampleCount)
        var sumSquares: Double = 0
        for idx in 0..<outputFrames {
            for ch in 0..<channelCount {
                let sample = outputPlanes[ch][idx]
                let clamped = sample.isFinite ? max(-1, min(1, sample)) : 0
                sumSquares += Double(clamped) * Double(clamped)
                pcm[idx * channelCount + ch] = Int16((clamped * 32_767).rounded())
            }
        }
        let rms = Float((sumSquares / Double(sampleCount)).squareRoot())
        let level = AudioLevels.normalized(rms: rms)

        let mono: [Float]?
        if includeMonoFloat {
            if channelCount == 1 {
                mono = outputPlanes[0]
            } else {
                var mixed = [Float](repeating: 0, count: outputFrames)
                let left = outputPlanes[0]
                let right = outputPlanes[1]
                for idx in 0..<outputFrames {
                    mixed[idx] = (left[idx] + right[idx]) * 0.5
                }
                mono = mixed
            }
        } else {
            mono = nil
        }

        return ProcessedAudioChunk(
            pcm16: pcm,
            frames: outputFrames,
            level: level,
            monoFloat: mono
        )
    }

    private func resample(
        planes: [[Float]],
        inputFrames: Int,
        converter: AVAudioConverter,
        sourceFormat: AVAudioFormat,
        targetFormat: AVAudioFormat
    ) throws -> (planes: [[Float]], frames: Int) {
        guard let sourceBuffer = AVAudioPCMBuffer(
            pcmFormat: sourceFormat,
            frameCapacity: AVAudioFrameCount(inputFrames)
        ), let srcData = sourceBuffer.floatChannelData else {
            throw AudioCaptureError.converterUnavailable
        }
        sourceBuffer.frameLength = AVAudioFrameCount(inputFrames)
        for ch in 0..<channelCount {
            planes[ch].withUnsafeBufferPointer { ptr in
                if let base = ptr.baseAddress {
                    srcData[ch].update(from: base, count: inputFrames)
                }
            }
        }

        let ratio = targetSampleRate / inputFormat.mSampleRate
        let capacity = AVAudioFrameCount(max(1_024, Int(ceil(Double(inputFrames) * ratio)) + 64))
        var result = (0..<channelCount).map { _ in [Float]() }
        var totalFrames = 0
        var supplied = false

        while true {
            guard let targetBuffer = AVAudioPCMBuffer(
                pcmFormat: targetFormat,
                frameCapacity: capacity
            ) else {
                throw AudioCaptureError.converterUnavailable
            }

            var conversionError: NSError?
            let status = converter.convert(to: targetBuffer, error: &conversionError) { _, outStatus in
                if supplied {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                supplied = true
                outStatus.pointee = .haveData
                return sourceBuffer
            }

            if status == .error || conversionError != nil {
                throw AudioCaptureError.captureFailed(
                    conversionError?.localizedDescription ?? "system audio resampling failed"
                )
            }

            let frames = Int(targetBuffer.frameLength)
            if frames > 0, let dstData = targetBuffer.floatChannelData {
                for ch in 0..<channelCount {
                    result[ch].append(contentsOf: UnsafeBufferPointer(start: dstData[ch], count: frames))
                }
                totalFrames += frames
            }
            if status != .haveData || frames == 0 {
                break
            }
        }
        return (result, totalFrames)
    }

    private static func describe(_ format: AudioStreamBasicDescription) -> String {
        "\(format.mSampleRate) Hz, \(format.mChannelsPerFrame) ch, "
            + "\(format.mBitsPerChannel) bit, flags \(format.mFormatFlags)"
    }
}
