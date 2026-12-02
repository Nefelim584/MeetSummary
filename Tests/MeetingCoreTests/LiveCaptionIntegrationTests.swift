import Foundation
@testable import MeetingCore
import Testing

@Suite("Live caption integration")
struct LiveCaptionIntegrationTests {
    @Test(
        .enabled(
            if: ProcessInfo.processInfo.environment["MEETSUM_RUN_LIVE_INTEGRATION"] == "1"
        )
    )
    func transcribesSyntheticLiveAudio() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let audioURL = root.appendingPathComponent("live.aiff")
        let say = await ProcessRunner().run(
            executable: URL(fileURLWithPath: "/usr/bin/say"),
            arguments: [
                "-o", audioURL.path,
                "Hello, this is a live caption test.",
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
            logs: root.appendingPathComponent("Logs", isDirectory: true),
            vault: realPaths.vault
        )
        let samples = try TranscriptionDependencies.live(paths: paths)
            .convertAudio(audioURL)
        #expect(!samples.isEmpty)

        let config = LiveCaptionConfig(
            windowSeconds: 1.0,
            overlapSeconds: 0.2,
            maxBufferSeconds: 4.0,
            minSpeechRMS: 0.001,
            sourceSampleRate: 16_000,
            targetSampleRate: 16_000
        )
        var dependencies = LiveCaptionDependencies.live(paths: paths)
        dependencies.pauseReason = { nil }
        let service = LiveCaptionService(
            dependencies: dependencies,
            config: config
        )
        let box = LiveEventBox()
        let collector = Task {
            for await event in service.events {
                await box.append(event)
            }
        }

        await service.start()
        let chunkSize = 4_000
        var index = 0
        while index < samples.count {
            let end = min(index + chunkSize, samples.count)
            service.enqueue(
                track: .system,
                samples: Array(samples[index..<end]),
                sampleRate: 16_000
            )
            index = end
        }

        let segments = try await waitForSegments(box: box, timeout: 20)
        let text = segments
            .filter(\.isFinal)
            .map(\.text)
            .joined(separator: " ")
            .lowercased()
        #expect(
            text.contains("hello") || text.contains("live") || text.contains("test"),
            "live transcript was: \(text)"
        )

        await service.stop()
        let status = service.currentStatus
        #expect(status == .stopped)
        collector.cancel()
    }

    private func waitForSegments(
        box: LiveEventBox,
        timeout: TimeInterval
    ) async throws -> [LiveCaptionSegment] {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let segments = await box.segments()
            if segments.contains(where: \.isFinal) {
                return segments
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return await box.segments()
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryLiveTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private actor LiveEventBox {
    private var events: [LiveCaptionEvent] = []

    func append(_ event: LiveCaptionEvent) {
        events.append(event)
    }

    func segments() -> [LiveCaptionSegment] {
        events.compactMap { event in
            if case .segment(let segment) = event { return segment }
            return nil
        }
    }
}
