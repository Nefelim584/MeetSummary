import Foundation
@testable import MeetingCore
import Testing

@Suite("WAV writer")
struct WAVWriterTests {
    @Test func writesValidMonoHeaderAndData() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("mono.wav")

        let writer = try WAVFileWriter(url: url, sampleRate: 48_000, channelCount: 1)
        let frames = 480
        let samples = [Int16](repeating: 123, count: frames)
        try samples.withUnsafeBufferPointer { buffer in
            try writer.write(buffer.baseAddress!, frameCount: frames)
        }
        try writer.finish()

        let data = try Data(contentsOf: url)
        #expect(String(decoding: data[0..<4], as: UTF8.self) == "RIFF")
        #expect(String(decoding: data[8..<12], as: UTF8.self) == "WAVE")
        #expect(String(decoding: data[12..<16], as: UTF8.self) == "fmt ")
        #expect(le16(data, 20) == 1)
        #expect(le16(data, 22) == 1)
        #expect(le32(data, 24) == 48_000)
        #expect(le16(data, 34) == 16)
        #expect(String(decoding: data[36..<40], as: UTF8.self) == "data")
        #expect(le32(data, 4) == UInt32(36 + frames * 2))
        #expect(le32(data, 40) == UInt32(frames * 2))
        #expect(data.count == 44 + frames * 2)
        #expect(writer.frameCount == Int64(frames))
    }

    @Test func writesStereoAcrossMultipleChunks() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("stereo.wav")

        let writer = try WAVFileWriter(url: url, sampleRate: 48_000, channelCount: 2)
        let first = [Int16](repeating: 1, count: 100 * 2)
        let second = [Int16](repeating: -1, count: 50 * 2)
        try first.withUnsafeBufferPointer { try writer.write($0.baseAddress!, frameCount: 100) }
        try second.withUnsafeBufferPointer { try writer.write($0.baseAddress!, frameCount: 50) }
        try writer.finish()
        try writer.finish()

        let data = try Data(contentsOf: url)
        #expect(le16(data, 22) == 2)
        #expect(le16(data, 32) == 4)
        #expect(le32(data, 28) == 48_000 * 2 * 2)
        #expect(le32(data, 40) == UInt32(150 * 2 * 2))
        #expect(data.count == 44 + 150 * 2 * 2)
        #expect(writer.frameCount == 150)
    }

    @Test func finalizesEmptyFile() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("empty.wav")

        let writer = try WAVFileWriter(url: url, sampleRate: 16_000, channelCount: 1)
        try writer.finish()
        let data = try Data(contentsOf: url)
        #expect(data.count == 44)
        #expect(le32(data, 4) == 36)
        #expect(le32(data, 40) == 0)
        #expect(writer.frameCount == 0)
    }

    @Test func rejectsInvalidFormat() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("invalid-\(UUID().uuidString).wav")
        do {
            _ = try WAVFileWriter(url: url, sampleRate: 0, channelCount: 1)
            Issue.record("expected invalid format error")
        } catch let error as WAVWriterError {
            if case .invalidFormat = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test func enforcesMaxDataBytesDuringWrite() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("capped.wav")

        // 100 bytes cap = 50 mono 16-bit frames.
        let writer = try WAVFileWriter(
            url: url,
            sampleRate: 16_000,
            channelCount: 1,
            maxDataBytes: 100,
            headerSyncIntervalSeconds: 5
        )
        let okChunk = [Int16](repeating: 42, count: 50)
        try okChunk.withUnsafeBufferPointer { try writer.write($0.baseAddress!, frameCount: 50) }

        let overflow = [Int16](repeating: 7, count: 1)
        do {
            try overflow.withUnsafeBufferPointer { try writer.write($0.baseAddress!, frameCount: 1) }
            Issue.record("expected WAVWriterError.tooLarge during write")
        } catch let error as WAVWriterError {
            if case .tooLarge = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        }
        try writer.finish()
        #expect(writer.frameCount == 50)
    }

    @Test func refreshesHeaderPeriodicallyBeforeFinish() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("periodic.wav")

        let writer = try WAVFileWriter(
            url: url,
            sampleRate: 16_000,
            channelCount: 1,
            headerSyncIntervalSeconds: 0.1
        )
        let frames = 1_600
        let samples = [Int16](repeating: 500, count: frames)
        try samples.withUnsafeBufferPointer { try writer.write($0.baseAddress!, frameCount: frames) }

        // Even before finish(), the on-disk WAV header reflects written data.
        let midData = try Data(contentsOf: url)
        #expect(le32(midData, 4) == UInt32(36 + frames * 2))
        #expect(le32(midData, 40) == UInt32(frames * 2))

        // Subsequent writes still append cleanly after the periodic seek.
        try samples.withUnsafeBufferPointer { try writer.write($0.baseAddress!, frameCount: frames) }
        try writer.finish()
        let finalData = try Data(contentsOf: url)
        #expect(finalData.count == 44 + frames * 4)
        #expect(le32(finalData, 40) == UInt32(frames * 4))
    }

    @Test func queuedWriterDrainsAndIgnoresLateCallbacksAfterFinish() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("queued.wav")

        let writer = try QueuedWAVWriter(
            url: url,
            sampleRate: 48_000,
            channelCount: 1,
            label: "test"
        )
        let chunk = [Int16](repeating: 100, count: 480)
        for _ in 0..<20 {
            writer.enqueue(chunk, frameCount: 480)
        }
        try writer.finish()

        // Late callbacks arriving after finish() must not error or corrupt the file.
        writer.enqueue(chunk, frameCount: 480)
        let data = try Data(contentsOf: url)
        let expectedFrames = 20 * 480
        let expectedBytes = expectedFrames * 2
        #expect(writer.frameCount == Int64(expectedFrames))
        #expect(le32(data, 40) == UInt32(expectedBytes))
        #expect(data.count == 44 + expectedBytes)
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryWAVTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func le16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func le32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
