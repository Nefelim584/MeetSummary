import Foundation
@testable import MeetingCore
import Testing

@Suite("Say integration")
struct SayIntegrationTests {
    @Test(
        .enabled(
            if: ProcessInfo.processInfo.environment["MEETSUM_RUN_SAY_INTEGRATION"] == "1"
        )
    )
    func transcribesSyntheticSystemAudio() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let id = UUID()
        let meetingDirectory = root
            .appendingPathComponent("Recordings", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: meetingDirectory,
            withIntermediateDirectories: true
        )
        let audioURL = meetingDirectory.appendingPathComponent("system.aiff")

        let say = await ProcessRunner().run(
            executable: URL(fileURLWithPath: "/usr/bin/say"),
            arguments: [
                "-o", audioURL.path,
                "Hello, this is a synthetic transcription test.",
            ],
            timeout: 30
        )
        #expect(say.succeeded)
        #expect(FileManager.default.fileExists(atPath: audioURL.path))

        let realPaths = AppConfig.live().paths
        let paths = Paths(
            appSupport: root.appendingPathComponent("AppSupport", isDirectory: true),
            recordings: root.appendingPathComponent("Recordings", isDirectory: true),
            models: realPaths.models,
            logs: realPaths.logs,
            vault: realPaths.vault
        )
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let meeting = MeetingMetadata(
            id: id,
            title: "Synthetic say test",
            createdAt: date,
            updatedAt: date,
            macOSVersion: "26.7.3",
            status: .finished,
            durationSeconds: 4,
            directory: meetingDirectory.path,
            tracks: [
                AudioTrackMetadata(
                    kind: .system,
                    fileName: "system.aiff",
                    sampleRate: 22_050,
                    channelCount: 1,
                    durationSeconds: 4,
                    firstHostTime: 0,
                    startOffsetSeconds: 0
                ),
            ]
        )

        let service = TranscriptionService(paths: paths)
        let result = try await service.transcribe(
            meeting: meeting,
            tracks: [.system],
            force: true
        )
        let text = result.transcript.track(.system)?
            .segments.map(\.text).joined(separator: " ").lowercased() ?? ""
        #expect(text.contains("hello") || text.contains("test"))
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummarySayTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
