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

/// Incremental 16-bit PCM WAV writer. Header sizes are refreshed periodically
/// during long writes and finalized on `finish()`.
public final class WAVFileWriter: AudioSampleSink, @unchecked Sendable {
    public static let maxDataBytes: UInt64 = UInt64(UInt32.max) - 36

    public let sampleRate: Double
    public let channelCount: Int

    private let maxDataBytes: UInt64
    private let headerSyncFrameInterval: Int64
    private let lock = NSLock()
    private var handle: FileHandle?
    private var frames: Int64 = 0
    private var framesSinceHeaderSync: Int64 = 0
    private var finished = false

    public var frameCount: Int64 {
        lock.withLock { frames }
    }

    public convenience init(url: URL, sampleRate: Double, channelCount: Int) throws {
        try self.init(
            url: url,
            sampleRate: sampleRate,
            channelCount: channelCount,
            maxDataBytes: Self.maxDataBytes,
            headerSyncIntervalSeconds: 5
        )
    }

    init(
        url: URL,
        sampleRate: Double,
        channelCount: Int,
        maxDataBytes: UInt64 = WAVFileWriter.maxDataBytes,
        headerSyncIntervalSeconds: TimeInterval = 5
    ) throws {
        guard sampleRate >= 8_000, sampleRate <= 384_000, channelCount > 0, channelCount <= 8 else {
            throw WAVWriterError.invalidFormat(
                "sampleRate=\(sampleRate), channels=\(channelCount)"
            )
        }
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.maxDataBytes = min(maxDataBytes, Self.maxDataBytes)
        self.headerSyncFrameInterval = max(1, Int64((sampleRate * max(0.1, headerSyncIntervalSeconds)).rounded()))

        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let handle = FileHandle(forWritingAtPath: url.path)
        else {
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

        let bytesPerFrame = UInt64(channelCount * MemoryLayout<Int16>.size)
        let currentBytes = UInt64(frames) * bytesPerFrame
        let additionalBytes = UInt64(frameCount) * bytesPerFrame
        guard additionalBytes <= maxDataBytes, currentBytes <= maxDataBytes - additionalBytes else {
            throw WAVWriterError.tooLarge
        }

        let byteCount = Int(additionalBytes)
        let data = Data(bytes: samples, count: byteCount)
        do {
            try handle.write(contentsOf: data)
            frames += Int64(frameCount)
            framesSinceHeaderSync += Int64(frameCount)
            if framesSinceHeaderSync >= headerSyncFrameInterval {
                try patchHeaderSizesLocked(handle: handle, dataBytes: currentBytes + additionalBytes)
                try handle.seekToEnd()
                framesSinceHeaderSync = 0
            }
        } catch let error as WAVWriterError {
            throw error
        } catch {
            throw WAVWriterError.writeFailed(error.localizedDescription)
        }
    }

    public func finish() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, let handle else { return }

        let dataBytes = UInt64(frames) * UInt64(channelCount) * 2
        guard dataBytes <= maxDataBytes else {
            try? handle.close()
            finished = true
            self.handle = nil
            throw WAVWriterError.tooLarge
        }

        do {
            try patchHeaderSizesLocked(handle: handle, dataBytes: dataBytes)
            try handle.close()
            finished = true
            self.handle = nil
        } catch {
            try? handle.close()
            finished = true
            self.handle = nil
            throw WAVWriterError.finishFailed(error.localizedDescription)
        }
    }

    private func patchHeaderSizesLocked(handle: FileHandle, dataBytes: UInt64) throws {
        var riffSize = UInt32(36 + dataBytes).littleEndian
        try handle.seek(toOffset: 4)
        try handle.write(contentsOf: Data(bytes: &riffSize, count: 4))

        var chunkSize = UInt32(dataBytes).littleEndian
        try handle.seek(toOffset: 40)
        try handle.write(contentsOf: Data(bytes: &chunkSize, count: 4))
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

/// Decouples synchronous disk I/O and logging from audio capture callbacks via
/// a bounded serial writer queue.
final class QueuedWAVWriter: @unchecked Sendable {
    private let writer: WAVFileWriter
    private let queue: DispatchQueue
    private let maxPendingBytes: Int
    private let lock = NSLock()
    private var pendingBytes = 0
    private var closed = false
    private var firstError: Error?

    var frameCount: Int64 {
        writer.frameCount
    }

    init(
        url: URL,
        sampleRate: Double,
        channelCount: Int,
        label: String,
        maxPendingBytes: Int = 32 * 1024 * 1024
    ) throws {
        self.writer = try WAVFileWriter(url: url, sampleRate: sampleRate, channelCount: channelCount)
        self.queue = DispatchQueue(
            label: "com.nefelim584.MeetSummary.wav-writer.\(label)",
            qos: .utility
        )
        self.maxPendingBytes = max(65_536, maxPendingBytes)
    }

    /// Enqueues PCM samples without performing file I/O on the caller's thread.
    /// Silently ignores late callbacks that arrive after `finish()` begins.
    func enqueue(_ samples: [Int16], frameCount: Int) {
        guard frameCount > 0, !samples.isEmpty else { return }
        let byteCount = frameCount * writer.channelCount * MemoryLayout<Int16>.size

        let shouldWrite: Bool = lock.withLock {
            guard !closed, firstError == nil else { return false }
            guard pendingBytes + byteCount <= maxPendingBytes else {
                firstError = WAVWriterError.writeFailed("disk write queue overflow")
                return false
            }
            pendingBytes += byteCount
            return true
        }
        guard shouldWrite else { return }

        queue.async { [weak self] in
            guard let self else { return }
            defer {
                self.lock.withLock {
                    self.pendingBytes = max(0, self.pendingBytes - byteCount)
                }
            }
            do {
                try samples.withUnsafeBufferPointer { buffer in
                    guard let baseAddress = buffer.baseAddress else { return }
                    try self.writer.write(baseAddress, frameCount: frameCount)
                }
            } catch {
                self.recordError(error)
            }
        }
    }

    func recordExternalError(_ error: Error) {
        queue.async { [weak self] in
            self?.recordError(error)
        }
    }

    func finish() throws {
        lock.withLock {
            closed = true
        }
        queue.sync {}
        try writer.finish()
        let error = lock.withLock { firstError }
        if let error {
            throw error
        }
    }

    private func recordError(_ error: Error) {
        let shouldLog: Bool = lock.withLock {
            guard firstError == nil else { return false }
            firstError = error
            return true
        }
        if shouldLog {
            Log.error(.capture, "WAV writer error: \(error.localizedDescription)")
        }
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
