import Foundation
@testable import MeetingCore
import Testing

@Suite("Recording session")
struct RecordingSessionTests {
    @Test func startsAndFinalizesMetadata() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makePaths(root: root)
        let mic = MockCapture(
            firstHostTime: 1_000,
            frameCount: 48_000,
            sampleRate: 48_000,
            channelCount: 1
        )
        let system = MockCapture(
            firstHostTime: 49_000,
            frameCount: 24_000,
            sampleRate: 48_000,
            channelCount: 2
        )
        let session = makeSession(paths: paths, mic: mic, system: system)

        let active = try await session.start(title: "Test meeting")
        #expect(session.state == .recording)
        #expect(active.status == .recording)
        #expect(active.tracks.count == 2)
        #expect(mic.startCount == 1)
        #expect(system.startCount == 1)

        let activeOnDisk = try MeetingMetadataStore.load(
            from: URL(fileURLWithPath: active.directory)
        )
        #expect(activeOnDisk.status == .recording)
        #expect(activeOnDisk.audioRetention == .ephemeral)

        let finished = try session.stop()
        #expect(session.state == .finished)
        #expect(finished.status == .finished)
        #expect(finished.durationSeconds == 1.0)
        #expect(mic.stopCount == 1)
        #expect(mic.finishCount == 1)
        #expect(system.stopCount == 1)
        #expect(system.finishCount == 1)
        #expect(finished.track(.mic)?.startOffsetSeconds == 0)
        #expect((finished.track(.system)?.startOffsetSeconds ?? 0) > 0)

        let loaded = try MeetingMetadataStore.load(from: URL(fileURLWithPath: finished.directory))
        #expect(loaded.id == finished.id)
        #expect(loaded.status == .finished)
        #expect(loaded.durationSeconds == finished.durationSeconds)
        #expect(loaded.tracks == finished.tracks)
    }

    @Test func cancelMarksMeetingCancelled() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makePaths(root: root)
        let session = makeSession(
            paths: paths,
            mic: MockCapture(firstHostTime: 1_000, frameCount: 48_000),
            system: MockCapture(firstHostTime: 1_000, frameCount: 48_000)
        )

        let active = try await session.start(title: "Cancelled", audioRetention: .keep)
        let directory = active.resolvedDirectory()
        for kind in TrackKind.allCases {
            try Data("synthetic".utf8).write(to: directory.appendingPathComponent(kind.fileName))
        }

        // Even a forced sweep must not interrupt a writer. Explicit cancel overrides keep.
        let library = try MeetingLibrary(paths: paths)
        let sweep = try MeetingAudioPurgeService.purge(paths: paths, library: library, scope: .all)
        #expect(sweep.busyMeetings == 1)
        #expect(active.availableAudioTracks == [.mic, .system])
        try session.cancel()
        #expect(active.availableAudioTracks.isEmpty)
        #expect(session.state == .finished)
        let meetings = MeetingMetadataStore.list(in: paths.recordings)
        #expect(meetings.count == 1)
        #expect(meetings[0].status == .cancelled)
        #expect(meetings[0].audioDeletedAt != nil)
    }

    @Test func freeSpaceGuardStopsBeforeCapture() async {
        let root = try? temporaryDirectory()
        guard let root else {
            Issue.record("could not create temporary directory")
            return
        }
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makePaths(root: root)
        let mic = MockCapture(firstHostTime: 1_000, frameCount: 48_000)
        let system = MockCapture(firstHostTime: 1_000, frameCount: 48_000)
        let session = makeSession(
            paths: paths,
            mic: mic,
            system: system,
            availableDiskBytes: 0
        )

        do {
            _ = try await session.start(title: "No space")
            Issue.record("expected insufficient disk space")
        } catch let error as RecordingError {
            if case .insufficientDiskSpace = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        } catch {
            Issue.record("unexpected error: \(error)")
        }
        #expect(session.state == .failed)
        #expect(mic.startCount == 0)
        #expect(system.startCount == 0)
    }

    @Test func deniedMicrophoneStopsBeforeCapture() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makePaths(root: root)
        let mic = MockCapture(firstHostTime: 1_000, frameCount: 48_000)
        let system = MockCapture(firstHostTime: 1_000, frameCount: 48_000)
        let session = makeSession(
            paths: paths,
            mic: mic,
            system: system,
            microphonePermission: .denied
        )

        do {
            _ = try await session.start(title: "Denied")
            Issue.record("expected permission error")
        } catch let error as RecordingError {
            if case .microphonePermissionDenied = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        }
        #expect(session.state == .failed)
        #expect(mic.startCount == 0)
        #expect(system.startCount == 0)
    }

    @Test func deniedSystemAudioStopsBeforeCapture() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makePaths(root: root)
        let mic = MockCapture(firstHostTime: 1_000, frameCount: 48_000)
        let system = MockCapture(firstHostTime: 1_000, frameCount: 48_000)
        let session = makeSession(
            paths: paths,
            mic: mic,
            system: system,
            systemAudioPermission: .denied
        )

        do {
            _ = try await session.start(title: "Denied")
            Issue.record("expected permission error")
        } catch let error as RecordingError {
            if case .systemAudioPermissionDenied = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        }
        #expect(session.state == .failed)
        #expect(mic.startCount == 0)
        #expect(system.startCount == 0)
    }

    @Test func liveAudioHandlerReceivesBothTracks() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makePaths(root: root)
        let mic = MockCapture(firstHostTime: 1_000, frameCount: 48_000)
        let system = MockCapture(firstHostTime: 1_000, frameCount: 48_000)
        let micCallbacks = CallbackBox()
        let systemCallbacks = CallbackBox()
        let received = LiveFrameBox()

        let session = RecordingSession(
            paths: paths,
            micFactory: { _, callbacks in
                micCallbacks.set(callbacks)
                return mic
            },
            systemFactory: { _, callbacks in
                systemCallbacks.set(callbacks)
                return system
            },
            availableDiskBytes: { _ in 10_000_000_000 },
            requestMicrophonePermission: { .authorized },
            requestSystemAudioPermission: { .authorized }
        )

        _ = try await session.start(title: "Live", liveAudio: { track, samples, rate in
            received.append(track: track, samples: samples, sampleRate: rate)
        })

        micCallbacks.value?.samples?([0.1, 0.2])
        systemCallbacks.value?.samples?([0.3, 0.4])

        let frames = received.frames
        #expect(frames.count == 2)
        #expect(frames[0].track == .mic)
        #expect(frames[0].samples == [0.1, 0.2])
        #expect(frames[0].sampleRate == 48_000)
        #expect(frames[1].track == .system)
        #expect(frames[1].samples == [0.3, 0.4])
        _ = try session.stop()
    }

    @Test func captureStartFailureCleansUpAbortedMeetingDirectory() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makePaths(root: root)
        let mic = MockCapture(firstHostTime: 1_000, frameCount: 0)
        let system = MockCapture(firstHostTime: 1_000, frameCount: 0)
        system.startError = CaptureFailure()
        let session = makeSession(paths: paths, mic: mic, system: system)

        do {
            _ = try await session.start(title: "Failure")
            Issue.record("expected capture failure")
        } catch {
            // expected
        }
        #expect(session.state == .failed)
        #expect(mic.startCount == 1)
        #expect(mic.stopCount == 1)
        #expect(system.startCount == 1)

        let meetings = MeetingMetadataStore.list(in: paths.recordings)
        #expect(meetings.isEmpty)
    }

    @Test func stopBeforeStartThrowsInvalidState() {
        let root = try? temporaryDirectory()
        guard let root else {
            Issue.record("could not create temporary directory")
            return
        }
        defer { try? FileManager.default.removeItem(at: root) }
        let session = makeSession(
            paths: makePaths(root: root),
            mic: MockCapture(firstHostTime: nil, frameCount: 0),
            system: MockCapture(firstHostTime: nil, frameCount: 0)
        )

        do {
            _ = try session.stop()
            Issue.record("expected invalid state error")
        } catch let error as RecordingError {
            if case .invalidState = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    private func makeSession(
        paths: Paths,
        mic: MockCapture,
        system: MockCapture,
        availableDiskBytes: Int64 = 10_000_000_000,
        microphonePermission: MicrophoneAuthorization = .authorized,
        systemAudioPermission: SystemAudioAuthorization = .authorized
    ) -> RecordingSession {
        RecordingSession(
            paths: paths,
            micFactory: { _, _ in mic },
            systemFactory: { _, _ in system },
            availableDiskBytes: { _ in availableDiskBytes },
            requestMicrophonePermission: { microphonePermission },
            requestSystemAudioPermission: { systemAudioPermission }
        )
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
            .appendingPathComponent("MeetSummarySessionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private final class MockCapture: AudioCapturing, @unchecked Sendable {
    var firstHostTime: UInt64?
    var frameCount: Int64
    let sampleRate: Double
    let channelCount: Int
    var startError: Error?
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var finishCount = 0

    init(
        firstHostTime: UInt64?,
        frameCount: Int64,
        sampleRate: Double = 48_000,
        channelCount: Int = 1
    ) {
        self.firstHostTime = firstHostTime
        self.frameCount = frameCount
        self.sampleRate = sampleRate
        self.channelCount = channelCount
    }

    func start() throws {
        startCount += 1
        if let startError {
            throw startError
        }
    }

    func stop() {
        stopCount += 1
    }

    func finish() throws {
        finishCount += 1
    }
}

private struct CaptureFailure: Error, LocalizedError {
    var errorDescription: String? { "simulated capture failure" }
}

private final class CallbackBox: @unchecked Sendable {
    private let lock = NSLock()
    private var callbacks: CaptureCallbacks?

    func set(_ callbacks: CaptureCallbacks) {
        lock.withLock { self.callbacks = callbacks }
    }

    var value: CaptureCallbacks? {
        lock.withLock { callbacks }
    }
}

private final class LiveFrameBox: @unchecked Sendable {
    struct Frame {
        let track: TrackKind
        let samples: [Float]
        let sampleRate: Double
    }

    private let lock = NSLock()
    private var items: [Frame] = []

    func append(track: TrackKind, samples: [Float], sampleRate: Double) {
        lock.withLock {
            items.append(Frame(track: track, samples: samples, sampleRate: sampleRate))
        }
    }

    var frames: [Frame] {
        lock.withLock { items }
    }
}
