import CoreAudio
import Foundation

final class SystemAudioCapture: AudioCapturing, @unchecked Sendable {
    private let url: URL
    private let levelHandler: @Sendable (Float) -> Void
    private let interruptionHandler: @Sendable (String) -> Void
    private let samplesHandler: (@Sendable ([Float]) -> Void)?
    private let lock = NSLock()
    private let ioQueue = DispatchQueue(
        label: "com.nefelim584.MeetSummary.system-audio",
        qos: .userInitiated
    )

    private var tapID: AudioObjectID = 0
    private var aggregateDeviceID: AudioObjectID = 0
    private var ioProcID: AudioDeviceIOProcID?
    private var format: AudioStreamBasicDescription?
    private var writer: WAVFileWriter?
    private var firstHostTimeValue: UInt64?
    private var lastError: Error?
    private var running = false
    private var sampleRateValue: Double = 0
    private var channelCountValue: Int = 0
    private var scratch: [Int16] = []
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

        guard actualFormat.mSampleRate == 48_000 else {
            throw AudioCaptureError.unsupportedTapFormat(Self.describe(actualFormat))
        }
        guard actualFormat.mFormatID == kAudioFormatLinearPCM else {
            throw AudioCaptureError.unsupportedTapFormat(Self.describe(actualFormat))
        }

        let channels = Int(actualFormat.mChannelsPerFrame)
        guard channels == 1 || channels == 2 else {
            throw AudioCaptureError.unsupportedTapFormat(Self.describe(actualFormat))
        }
        let bits = Int(actualFormat.mBitsPerChannel)
        let isFloat = (actualFormat.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        guard (isFloat && bits == 32) || (!isFloat && bits == 16) else {
            throw AudioCaptureError.unsupportedTapFormat(Self.describe(actualFormat))
        }

        let writer = try WAVFileWriter(url: url, sampleRate: 48_000, channelCount: channels)
        lock.lock()
        self.writer = writer
        self.format = actualFormat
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
    }

    func finish() throws {
        lock.lock()
        let writer = self.writer
        let error = self.lastError
        lock.unlock()

        try writer?.finish()
        if let error {
            throw AudioCaptureError.captureFailed(error.localizedDescription)
        }
    }

    private func cleanup() {
        stop()
        lock.lock()
        let writer = self.writer
        self.writer = nil
        self.format = nil
        self.sampleRateValue = 0
        self.channelCountValue = 0
        lock.unlock()
        try? writer?.finish()
    }

    private func handleInput(
        _ inputData: UnsafePointer<AudioBufferList>,
        now: UnsafePointer<AudioTimeStamp>,
        inputTime: UnsafePointer<AudioTimeStamp>
    ) {
        lock.lock()
        let running = self.running
        let writer = self.writer
        let format = self.format
        lock.unlock()

        guard running, let writer, let format else { return }

        let hostTime = inputTime.pointee.mHostTime != 0
            ? inputTime.pointee.mHostTime
            : now.pointee.mHostTime
        if hostTime != 0 {
            setFirstHostTimeIfNeeded(hostTime)
        }

        let buffers = UnsafeMutableAudioBufferListPointer(
            UnsafeMutablePointer(mutating: inputData)
        )
        guard !buffers.isEmpty else { return }

        let channels = Int(format.mChannelsPerFrame)
        let isFloat = (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let nonInterleaved = (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let bytesPerSample = Int(format.mBitsPerChannel / 8)
        guard channels > 0, bytesPerSample > 0 else { return }

        let frames: Int
        if nonInterleaved {
            frames = Int(buffers[0].mDataByteSize) / bytesPerSample
        } else {
            frames = Int(buffers[0].mDataByteSize) / (bytesPerSample * channels)
        }
        guard frames > 0 else { return }

        let sampleCount = frames * channels
        if scratch.count < sampleCount {
            scratch = [Int16](repeating: 0, count: sampleCount)
        }

        if isFloat {
            if nonInterleaved {
                for channel in 0..<channels {
                    guard channel < buffers.count, let data = buffers[channel].mData else {
                        continue
                    }
                    let samples = data.assumingMemoryBound(to: Float.self)
                    let channelFrames = Int(buffers[channel].mDataByteSize) / 4
                    let count = min(frames, channelFrames)
                    for index in 0..<count {
                        scratch[index * channels + channel] = Self.int16(samples[index])
                    }
                }
            } else {
                guard let data = buffers[0].mData else { return }
                let samples = data.assumingMemoryBound(to: Float.self)
                for index in 0..<sampleCount {
                    scratch[index] = Self.int16(samples[index])
                }
            }
        } else if nonInterleaved {
            for channel in 0..<channels {
                guard channel < buffers.count, let data = buffers[channel].mData else {
                    continue
                }
                let samples = data.assumingMemoryBound(to: Int16.self)
                let channelFrames = Int(buffers[channel].mDataByteSize) / 2
                let count = min(frames, channelFrames)
                for index in 0..<count {
                    scratch[index * channels + channel] = samples[index]
                }
            }
        } else {
            guard let data = buffers[0].mData else { return }
            let samples = data.assumingMemoryBound(to: Int16.self)
            for index in 0..<sampleCount {
                scratch[index] = samples[index]
            }
        }

        let level = scratch.withUnsafeBufferPointer { samples -> Float in
            guard let address = samples.baseAddress else { return 0 }
            return AudioLevels.normalized(rms: AudioLevels.rms(address, count: sampleCount))
        }
        levelHandler(level)

        if let samplesHandler {
            samplesHandler(Self.monoFloatSamples(
                from: scratch,
                frames: frames,
                channels: channels
            ))
        }

        do {
            try scratch.withUnsafeBufferPointer { samples in
                guard let address = samples.baseAddress else { return }
                try writer.write(address, frameCount: frames)
            }
        } catch {
            record(error: error)
        }
    }

    private static func monoFloatSamples(
        from interleaved: [Int16],
        frames: Int,
        channels: Int
    ) -> [Float] {
        guard frames > 0, channels > 0 else { return [] }
        var mono = [Float](repeating: 0, count: frames)
        if channels == 1 {
            for index in 0..<frames {
                mono[index] = Float(interleaved[index]) / 32_768
            }
        } else {
            for index in 0..<frames {
                let left = Float(interleaved[index * channels]) / 32_768
                let right = Float(interleaved[index * channels + 1]) / 32_768
                mono[index] = (left + right) * 0.5
            }
        }
        return mono
    }

    private func setFirstHostTimeIfNeeded(_ hostTime: UInt64) {
        lock.lock()
        if firstHostTimeValue == nil {
            firstHostTimeValue = hostTime
        }
        lock.unlock()
    }

    private func record(error: Error) {
        lock.lock()
        if lastError == nil {
            lastError = error
        }
        lock.unlock()
        Log.error(.capture, "system audio capture error: \(error.localizedDescription)")
    }

    private static func int16(_ sample: Float) -> Int16 {
        guard sample.isFinite else { return 0 }
        let clamped = max(-1, min(1, sample))
        return Int16((clamped * 32_767).rounded())
    }

    private static func describe(_ format: AudioStreamBasicDescription) -> String {
        "\(format.mSampleRate) Hz, \(format.mChannelsPerFrame) ch, "
            + "\(format.mBitsPerChannel) bit, flags \(format.mFormatFlags)"
    }
}
