import Foundation
@testable import MeetingCore
import Testing

@Suite("Transcription pipeline")
struct TranscriptionPipelineTests {
    @Test func chunkBuilderSplitsLongSegments() {
        let chunks = ChunkBuilder.chunks(
            from: [SpeechSegment(startTime: 0, endTime: 40)],
            maxDuration: 18
        )
        #expect(chunks.count == 3)
        #expect(chunks.allSatisfy { $0.duration <= 18.0001 })
        #expect(chunks.first?.startTime == 0)
        #expect(chunks.last?.endTime == 40)
    }

    @Test func chunkBuilderKeepsShortSegments() {
        let input = [
            SpeechSegment(startTime: 1, endTime: 5),
            SpeechSegment(startTime: 10, endTime: 15),
        ]
        #expect(ChunkBuilder.chunks(from: input, maxDuration: 18) == input)
    }

    @Test func vadConfigIsBounded() {
        let config = SpeechSegmentationConfig.meeting
        #expect(config.maxSpeechDuration >= 15)
        #expect(config.maxSpeechDuration <= 20)
        #expect(config.speechPadding > 0)
        #expect(config.fluidConfig.maxSpeechDuration == config.maxSpeechDuration)
        #expect(config.cacheKey.contains("silero-vad"))
    }

    @Test func resamples44kStereoTo16kMono() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let wavURL = root.appendingPathComponent("input.wav")
        let writer = try WAVFileWriter(url: wavURL, sampleRate: 44_100, channelCount: 2)
        let frames = 44_100
        let samples = [Int16](repeating: 0, count: frames * 2)
        try samples.withUnsafeBufferPointer {
            try writer.write($0.baseAddress!, frameCount: frames)
        }
        try writer.finish()

        let paths = makePaths(root: root)
        let dependencies = TranscriptionDependencies.live(paths: paths)
        let converted = try dependencies.convertAudio(wavURL)
        #expect(converted.count > 15_800)
        #expect(converted.count < 16_200)
        #expect(converted.allSatisfy { $0.isFinite })
    }

    private func makePaths(root: URL) -> Paths {
        Paths(
            appSupport: root.appendingPathComponent("AppSupport", isDirectory: true),
            recordings: root.appendingPathComponent("Recordings", isDirectory: true),
            models: root.appendingPathComponent("Models", isDirectory: true),
            logs: root.appendingPathComponent("Logs", isDirectory: true),
            vault: root.appendingPathComponent("Vault", isDirectory: true)
        )
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryPipelineTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
