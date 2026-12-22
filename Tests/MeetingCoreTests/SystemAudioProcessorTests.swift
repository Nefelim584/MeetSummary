import CoreAudio
import Foundation
@testable import MeetingCore
import Testing

@Suite("System audio sample processor")
struct SystemAudioProcessorTests {
    @Test func resamples44100HzStereoFloatTo48000Hz() throws {
        let format = makeASBD(sampleRate: 44_100, channels: 2, isFloat: true, nonInterleaved: false)
        let processor = try SystemAudioSampleProcessor(inputFormat: format, targetSampleRate: 48_000)

        let inputFrames = 4_410
        var interleaved = [Float](repeating: 0, count: inputFrames * 2)
        for idx in 0..<inputFrames {
            let sample = Float(sin(2 * Double.pi * 440 * Double(idx) / 44_100) * 0.5)
            interleaved[idx * 2] = sample
            interleaved[idx * 2 + 1] = sample
        }

        var totalFrames = 0
        var maxLevel: Float = 0
        for _ in 0..<5 {
            if let chunk = try withSingleBufferList(&interleaved, channels: 2, body: { list in
                try processor.process(list, includeMonoFloat: true)
            }) {
                #expect(chunk.pcm16.count == chunk.frames * 2)
                #expect(chunk.monoFloat?.count == chunk.frames)
                totalFrames += chunk.frames
                maxLevel = max(maxLevel, chunk.level)
            }
        }
        // 5 * 0.1s = 0.5s -> 24,000 frames at 48 kHz minus initial filter lookahead.
        #expect(totalFrames > 23_400 && totalFrames <= 24_200)
        #expect(maxLevel > 0.1)
    }

    @Test func resamples16000HzMonoInt16To48000Hz() throws {
        let format = makeASBD(sampleRate: 16_000, channels: 1, isFloat: false, nonInterleaved: false)
        let processor = try SystemAudioSampleProcessor(inputFormat: format, targetSampleRate: 48_000)

        let inputFrames = 1_600
        var pcm = (0..<inputFrames).map { idx -> Int16 in
            Int16(sin(2 * Double.pi * 440 * Double(idx) / 16_000) * 16_000)
        }

        let chunk = try withSingleBufferList(&pcm, channels: 1) { list in
            try processor.process(list, includeMonoFloat: true)
        }
        let processed = try #require(chunk)
        #expect(abs(processed.frames - 4_800) <= 64)
        #expect(processed.pcm16.count == processed.frames)
        #expect(processed.monoFloat?.count == processed.frames)
        #expect(processed.level > 0.1)
    }

    @Test func zeroesShortNonInterleavedChannelTail() throws {
        let format = makeASBD(sampleRate: 48_000, channels: 2, isFloat: true, nonInterleaved: true)
        let processor = try SystemAudioSampleProcessor(inputFormat: format, targetSampleRate: 48_000)

        // First buffer fills both channels with 0.8.
        var fullLeft = [Float](repeating: 0.8, count: 10)
        var fullRight = [Float](repeating: 0.8, count: 10)
        _ = try withTwoChannelBufferList(&fullLeft, &fullRight, rightFrames: 10) { list in
            try processor.process(list, includeMonoFloat: false)
        }

        // Second buffer has only 4 frames in the right channel; tail frames 4..<10 must be zero.
        var left = [Float](repeating: 0.5, count: 10)
        var right = [Float](repeating: 0.5, count: 4)
        let chunk = try withTwoChannelBufferList(&left, &right, rightFrames: 4) { list in
            try processor.process(list, includeMonoFloat: false)
        }
        let processed = try #require(chunk)
        #expect(processed.frames == 10)
        for frame in 4..<10 {
            #expect(processed.pcm16[frame * 2 + 1] == 0)
        }
    }

    @Test func preservesSubInt16FloatSamplesInMonoFloat() throws {
        let format = makeASBD(sampleRate: 48_000, channels: 1, isFloat: true, nonInterleaved: false)
        let processor = try SystemAudioSampleProcessor(inputFormat: format, targetSampleRate: 48_000)

        // 1e-5 is below 1 LSB of Int16 (1/32767 ≈ 3.05e-5), so Int16 round-trip would lose it.
        var samples = [Float](repeating: 1e-5, count: 64)
        let chunk = try withSingleBufferList(&samples, channels: 1) { list in
            try processor.process(list, includeMonoFloat: true)
        }
        let processed = try #require(chunk)
        let mono = try #require(processed.monoFloat)
        #expect(processed.pcm16.allSatisfy { $0 == 0 })
        #expect(mono.allSatisfy { abs($0 - 1e-5) < 1e-7 })
    }

    private func makeASBD(
        sampleRate: Double,
        channels: UInt32,
        isFloat: Bool,
        nonInterleaved: Bool
    ) -> AudioStreamBasicDescription {
        let bits: UInt32 = isFloat ? 32 : 16
        let bytesPerSample = bits / 8
        var flags: AudioFormatFlags = isFloat ? kAudioFormatFlagIsFloat : kAudioFormatFlagIsSignedInteger
        flags |= kAudioFormatFlagIsPacked
        if nonInterleaved {
            flags |= kAudioFormatFlagIsNonInterleaved
        }
        let bytesPerFrame = nonInterleaved ? bytesPerSample : bytesPerSample * channels
        return AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: flags,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: channels,
            mBitsPerChannel: bits,
            mReserved: 0
        )
    }

    private func withSingleBufferList<T, R>(
        _ data: inout [T],
        channels: UInt32,
        body: (UnsafePointer<AudioBufferList>) throws -> R
    ) rethrows -> R {
        let byteSize = UInt32(data.count * MemoryLayout<T>.stride)
        return try data.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: channels,
                    mDataByteSize: byteSize,
                    mData: raw.baseAddress
                )
            )
            return try withUnsafePointer(to: &list, body)
        }
    }

    private func withTwoChannelBufferList<R>(
        _ left: inout [Float],
        _ right: inout [Float],
        rightFrames: Int,
        body: (UnsafePointer<AudioBufferList>) throws -> R
    ) rethrows -> R {
        let leftByteSize = UInt32(left.count * MemoryLayout<Float>.stride)
        let listPtr = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(listPtr.unsafeMutablePointer) }
        return try left.withUnsafeMutableBytes { leftRaw in
            try right.withUnsafeMutableBytes { rightRaw in
                listPtr[0] = AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: leftByteSize,
                    mData: leftRaw.baseAddress
                )
                listPtr[1] = AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: UInt32(rightFrames * MemoryLayout<Float>.stride),
                    mData: rightRaw.baseAddress
                )
                return try body(UnsafePointer(listPtr.unsafePointer))
            }
        }
    }
}
