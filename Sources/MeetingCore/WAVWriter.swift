import Foundation

public protocol AudioSampleSink: AnyObject {
    var sampleRate: Double { get }
    var channelCount: Int { get }
    var frameCount: Int64 { get }
    func write(_ samples: UnsafePointer<Int16>, frameCount: Int) throws
    func finish() throws
}

public enum WAVWriterError: Error, LocalizedError, Sendable {
    case invalidFormat(String)
    case openFailed(String)
    case writeFailed(String)
    case finishFailed(String)
    case tooLarge

    public var errorDescription: String? {
        switch self {
        case .invalidFormat(let message):
            return "invalid WAV format: \(message)"
        case .openFailed(let message):
            return "could not open WAV file: \(message)"
        case .writeFailed(let message):
            return "could not write WAV file: \(message)"
        case .finishFailed(let message):
            return "could not finalize WAV file: \(message)"
        case .tooLarge:
            return "recording exceeds the 4 GB WAV limit"
        }
    }
}

/// Incremental 16-bit PCM WAV writer. The data chunk size is patched on `finish()`.
public final class WAVFileWriter: AudioSampleSink, @unchecked Sendable {
    public let sampleRate: Double
    public let channelCount: Int

    private let lock = NSLock()
    private var handle: FileHandle?
    private var frames: Int64 = 0
    private var finished = false

    public var frameCount: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return frames
    }

    public init(url: URL, sampleRate: Double, channelCount: Int) throws {
        guard sampleRate >= 8_000, sampleRate <= 384_000, channelCount > 0, channelCount <= 8 else {
            throw WAVWriterError.invalidFormat(
                "sampleRate=\(sampleRate), channels=\(channelCount)"
            )
        }
        self.sampleRate = sampleRate
        self.channelCount = channelCount

        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let handle = FileHandle(forWritingAtPath: url.path) else {
            throw WAVWriterError.openFailed(url.path)
        }
        self.handle = handle
        do {
            try handle.write(contentsOf: Self.header(sampleRate: sampleRate, channelCount: channelCount, dataBytes: 0))
        } catch {
            try? handle.close()
            self.handle = nil
            throw WAVWriterError.openFailed(error.localizedDescription)
        }
    }

    deinit {
        try? handle?.close()
    }

    public func write(_ samples: UnsafePointer<Int16>, frameCount: Int) throws {
        guard frameCount > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !finished, let handle else {
            throw WAVWriterError.writeFailed("writer is closed")
        }

        let byteCount = frameCount * channelCount * MemoryLayout<Int16>.size
        let data = Data(bytes: samples, count: byteCount)
        do {
            try handle.write(contentsOf: data)
            frames += Int64(frameCount)
        } catch {
            throw WAVWriterError.writeFailed(error.localizedDescription)
        }
    }

    public func finish() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, let handle else { return }

        let dataBytes = UInt64(frames) * UInt64(channelCount) * 2
        guard dataBytes <= UInt64(UInt32.max) - 36 else {
            try? handle.close()
            finished = true
            self.handle = nil
            throw WAVWriterError.tooLarge
        }

        do {
            var riffSize = UInt32(36 + dataBytes).littleEndian
            try handle.seek(toOffset: 4)
            try handle.write(contentsOf: Data(bytes: &riffSize, count: 4))

            var chunkSize = UInt32(dataBytes).littleEndian
            try handle.seek(toOffset: 40)
            try handle.write(contentsOf: Data(bytes: &chunkSize, count: 4))

            try handle.close()
            finished = true
            self.handle = nil
        } catch {
            throw WAVWriterError.finishFailed(error.localizedDescription)
        }
    }

    private static func header(
        sampleRate: Double,
        channelCount: Int,
        dataBytes: UInt32
    ) -> Data {
        let rate = UInt32(sampleRate.rounded())
        let channels = UInt16(channelCount)
        let blockAlign = UInt16(channelCount * 2)
        let byteRate = rate * UInt32(channelCount) * 2
        let riffSize = UInt32(36) + dataBytes

        var data = Data(capacity: 44)
        data.append(contentsOf: Array("RIFF".utf8))
        data.appendLittleEndian(riffSize)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        data.appendLittleEndian(UInt32(16))
        data.appendLittleEndian(UInt16(1))
        data.appendLittleEndian(channels)
        data.appendLittleEndian(rate)
        data.appendLittleEndian(byteRate)
        data.appendLittleEndian(blockAlign)
        data.appendLittleEndian(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        data.appendLittleEndian(dataBytes)
        return data
    }
}

private extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var littleEndian = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndian) { bytes in
            append(contentsOf: bytes)
        }
    }
}
