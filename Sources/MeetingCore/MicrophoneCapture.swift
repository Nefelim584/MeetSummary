import AVFoundation
import Foundation

final class MicrophoneCapture: AudioCapturing, @unchecked Sendable {
    private let engine: AVAudioEngine
    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat
    private let converter: AVAudioConverter
    private let writer: WAVFileWriter
    private let levelHandler: @Sendable (Float) -> Void
    private let interruptionHandler: @Sendable (String) -> Void
    private let samplesHandler: (@Sendable ([Float]) -> Void)?
    private let lock = NSLock()

    private var firstHostTimeValue: UInt64?
    private var lastError: Error?
    private var running = false
    private var observer: NSObjectProtocol?

    let sampleRate: Double = 48_000
    let channelCount = 1

    var firstHostTime: UInt64? {
        lock.lock()
        defer { lock.unlock() }
        return firstHostTimeValue
    }

    var frameCount: Int64 {
        writer.frameCount
    }

    init(
        url: URL,
        levelHandler: @escaping @Sendable (Float) -> Void,
        interruptionHandler: @escaping @Sendable (String) -> Void,
        samplesHandler: (@Sendable ([Float]) -> Void)? = nil
    ) throws {
        let engine = AVAudioEngine()
        let inputFormat = engine.inputNode.inputFormat(forBus: 0)
        guard inputFormat.channelCount > 0, inputFormat.sampleRate > 0 else {
            throw AudioCaptureError.microphoneUnavailable
        }
        guard
            let outputFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 48_000,
                channels: 1,
                interleaved: false
            ),
            let converter = AVAudioConverter(from: inputFormat, to: outputFormat)
        else {
            throw AudioCaptureError.converterUnavailable
        }

        self.engine = engine
        self.inputFormat = inputFormat
        self.outputFormat = outputFormat
        self.converter = converter
        self.writer = try WAVFileWriter(url: url, sampleRate: 48_000, channelCount: 1)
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
        running = true
        lock.unlock()

        engine.inputNode.installTap(
            onBus: 0,
            bufferSize: 4096,
            format: inputFormat
        ) { [weak self] buffer, when in
            self?.handle(buffer: buffer, when: when)
        }

        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            self?.interruptionHandler("The microphone route changed; recording was stopped.")
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            stop()
            throw AudioCaptureError.captureFailed(error.localizedDescription)
        }
    }

    func stop() {
        lock.lock()
        guard running else {
            lock.unlock()
            return
        }
        running = false
        let observer = self.observer
        self.observer = nil
        lock.unlock()

        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    func finish() throws {
        try writer.finish()
        lock.lock()
        let error = lastError
        lock.unlock()
        if let error {
            throw AudioCaptureError.captureFailed(error.localizedDescription)
        }
    }

    private func handle(buffer: AVAudioPCMBuffer, when: AVAudioTime) {
        setFirstHostTimeIfNeeded(when.hostTime != 0 ? when.hostTime : HostTime.now())

        guard buffer.frameLength > 0 else { return }
        let ratio = 48_000.0 / inputFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard capacity > 0 else { return }
        guard let converted = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            return
        }

        var supplied = false
        var conversionError: NSError?
        let status = converter.convert(to: converted, error: &conversionError) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return buffer
        }

        if status == .error || conversionError != nil {
            record(error: conversionError ?? AudioCaptureError.captureFailed("microphone conversion failed"))
            return
        }

        let frameCount = Int(converted.frameLength)
        guard frameCount > 0, let channel = converted.floatChannelData?[0] else { return }

        levelHandler(AudioLevels.normalized(rms: AudioLevels.rms(channel, count: frameCount)))

        if let samplesHandler {
            samplesHandler(Array(UnsafeBufferPointer(start: channel, count: frameCount)))
        }

        var pcm = [Int16](repeating: 0, count: frameCount)
        for index in 0..<frameCount {
            pcm[index] = Self.int16(channel[index])
        }

        do {
            try pcm.withUnsafeBufferPointer { samples in
                guard let baseAddress = samples.baseAddress else { return }
                try writer.write(baseAddress, frameCount: frameCount)
            }
        } catch {
            record(error: error)
        }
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
        Log.error(.capture, "microphone capture error: \(error.localizedDescription)")
    }

    private static func int16(_ sample: Float) -> Int16 {
        guard sample.isFinite else { return 0 }
        let clamped = max(-1, min(1, sample))
        return Int16((clamped * 32_767).rounded())
    }
}
