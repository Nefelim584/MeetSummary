import Foundation
@testable import MeetingCore
import Testing

@Suite("Recording view model")
@MainActor
struct RecordingViewModelTests {
    @Test func startDoesNotTriggerSheetDismissalAndStopCompletesCleanly() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let mic = StubCapture(firstHostTime: 1_000, frameCount: 48_000)
        let system = StubCapture(firstHostTime: 1_000, frameCount: 48_000)
        let session = makeSession(root: root, mic: mic, system: system)
        let viewModel = RecordingViewModel(
            session: session,
            currentMicrophoneStatus: { .authorized },
            currentSystemAudioStatus: { .authorized }
        )

        #expect(viewModel.lastMeeting == nil)
        #expect(viewModel.autoDismissToken == 0)

        await viewModel.startAndWait()
        #expect(viewModel.activeMeeting != nil)
        #expect(viewModel.lastMeeting == nil)
        #expect(viewModel.autoDismissToken == 0)
        #expect(viewModel.consumeFinishedMeetingID() == nil)

        let startedID = try #require(viewModel.activeMeeting?.id)

        await viewModel.stopAndWait()
        #expect(viewModel.activeMeeting == nil)
        #expect(viewModel.lastMeeting?.id == startedID)
        #expect(viewModel.lastMeeting?.status == .finished)
        #expect(viewModel.autoDismissToken == 1)
        #expect(viewModel.consumeFinishedMeetingID() == startedID)
        // Second consumption returns nil so reopening/closing the sheet does not hijack selection.
        #expect(viewModel.consumeFinishedMeetingID() == nil)
    }

    @Test func startFailureKeepsLiveStatusDisabledWhenLiveCaptionsAreOff() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let mic = StubCapture(firstHostTime: 1_000, frameCount: 48_000)
        let system = StubCapture(firstHostTime: 1_000, frameCount: 48_000)
        system.startError = StubError()
        let session = makeSession(root: root, mic: mic, system: system)
        let viewModel = RecordingViewModel(
            session: session,
            isLiveCaptionsEnabled: { false },
            currentMicrophoneStatus: { .authorized },
            currentSystemAudioStatus: { .authorized }
        )

        await viewModel.startAndWait()
        #expect(viewModel.errorMessage != nil)
        #expect(viewModel.liveStatus == .disabled)
        #expect(viewModel.autoDismissToken == 0)
        #expect(viewModel.lastMeeting == nil)
    }

    @Test func startFailureMarksLiveStatusFailedWhenLiveCaptionsAreOn() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let mic = StubCapture(firstHostTime: 1_000, frameCount: 48_000)
        let system = StubCapture(firstHostTime: 1_000, frameCount: 48_000)
        system.startError = StubError()
        let session = makeSession(root: root, mic: mic, system: system)
        let viewModel = RecordingViewModel(
            session: session,
            isLiveCaptionsEnabled: { true },
            liveModelsAvailable: { false },
            currentMicrophoneStatus: { .authorized },
            currentSystemAudioStatus: { .authorized }
        )

        await viewModel.startAndWait()
        #expect(viewModel.errorMessage != nil)
        if case .failed = viewModel.liveStatus {
            // expected
        } else {
            Issue.record("expected liveStatus .failed, got \(viewModel.liveStatus)")
        }
    }

    @Test func titleRefreshesPerRecordingAndPreservesCustomInput() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let clock = MutableClock(Date(timeIntervalSince1970: 1_766_400_000))
        let mic = StubCapture(firstHostTime: 1_000, frameCount: 48_000)
        let system = StubCapture(firstHostTime: 1_000, frameCount: 48_000)
        let session = makeSession(root: root, mic: mic, system: system)
        let viewModel = RecordingViewModel(
            session: session,
            currentMicrophoneStatus: { .authorized },
            currentSystemAudioStatus: { .authorized },
            now: { clock.current }
        )

        let initialTitle = RecordingViewModel.defaultTitle(for: clock.current)
        #expect(viewModel.title == initialTitle)

        // Advance clock by 2 hours before opening the sheet again.
        clock.advance(by: 7_200)
        let refreshedTitle = RecordingViewModel.defaultTitle(for: clock.current)
        #expect(refreshedTitle != initialTitle)
        viewModel.prepareNewRecording()
        #expect(viewModel.title == refreshedTitle)

        // User enters a custom title; prepareNewRecording and start must keep it.
        viewModel.title = "Architecture review"
        clock.advance(by: 3_600)
        viewModel.prepareNewRecording()
        #expect(viewModel.title == "Architecture review")

        await viewModel.startAndWait()
        #expect(viewModel.activeMeeting?.title == "Architecture review")
        await viewModel.stopAndWait()

        // After finishing, the next recording gets a fresh timestamped default title.
        clock.advance(by: 3_600)
        let nextDefault = RecordingViewModel.defaultTitle(for: clock.current)
        viewModel.prepareNewRecording()
        #expect(viewModel.title == nextDefault)
    }

    @Test func doubleStartIsIgnoredWhileStarting() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let mic = StubCapture(firstHostTime: 1_000, frameCount: 48_000)
        let system = StubCapture(firstHostTime: 1_000, frameCount: 48_000)
        let session = RecordingSession(
            paths: makePaths(root: root),
            micFactory: { _, _ in mic },
            systemFactory: { _, _ in system },
            availableDiskBytes: { _ in 10_000_000_000 },
            requestMicrophonePermission: {
                try? await Task.sleep(for: .milliseconds(50))
                return .authorized
            },
            requestSystemAudioPermission: { .authorized }
        )
        let viewModel = RecordingViewModel(
            session: session,
            currentMicrophoneStatus: { .authorized },
            currentSystemAudioStatus: { .authorized }
        )

        viewModel.start()
        #expect(viewModel.isBusy)
        #expect(!viewModel.canStart)
        viewModel.start()

        await viewModel.startAndWait()
        #expect(viewModel.errorMessage == nil)
        #expect(mic.startCount == 1)
        #expect(system.startCount == 1)

        await viewModel.stopAndWait()
    }

    @Test func interruptionUpdatesLastMeetingWithoutAutoDismissing() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let mic = StubCapture(firstHostTime: 1_000, frameCount: 48_000)
        let system = StubCapture(firstHostTime: 1_000, frameCount: 48_000)
        let micCallbacks = CallbackHolder()
        let session = RecordingSession(
            paths: makePaths(root: root),
            micFactory: { _, callbacks in
                micCallbacks.set(callbacks)
                return mic
            },
            systemFactory: { _, _ in system },
            availableDiskBytes: { _ in 10_000_000_000 },
            requestMicrophonePermission: { .authorized },
            requestSystemAudioPermission: { .authorized }
        )
        let viewModel = RecordingViewModel(
            session: session,
            currentMicrophoneStatus: { .authorized },
            currentSystemAudioStatus: { .authorized }
        )

        await viewModel.startAndWait()
        let activeID = try #require(viewModel.activeMeeting?.id)

        micCallbacks.value?.interruption("Microphone unplugged.")

        let deadline = Date().addingTimeInterval(2)
        while viewModel.state != .finished && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }

        #expect(viewModel.state == .finished)
        #expect(viewModel.warningMessage == "Microphone unplugged.")
        #expect(viewModel.lastMeeting?.id == activeID)
        #expect(viewModel.autoDismissToken == 0)
        #expect(viewModel.consumeFinishedMeetingID() == activeID)
    }

    private func makeSession(
        root: URL,
        mic: StubCapture,
        system: StubCapture
    ) -> RecordingSession {
        RecordingSession(
            paths: makePaths(root: root),
            micFactory: { _, _ in mic },
            systemFactory: { _, _ in system },
            availableDiskBytes: { _ in 10_000_000_000 },
            requestMicrophonePermission: { .authorized },
            requestSystemAudioPermission: { .authorized }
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
            .appendingPathComponent("MeetSummaryVMTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date

    init(_ date: Date) {
        self.date = date
    }

    var current: Date {
        lock.withLock { date }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { date = date.addingTimeInterval(seconds) }
    }
}

private final class CallbackHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var callbacks: CaptureCallbacks?

    func set(_ value: CaptureCallbacks) {
        lock.withLock { callbacks = value }
    }

    var value: CaptureCallbacks? {
        lock.withLock { callbacks }
    }
}

private struct StubError: Error, LocalizedError {
    var errorDescription: String? { "simulated capture start failure" }
}

private final class StubCapture: AudioCapturing, @unchecked Sendable {
    var firstHostTime: UInt64?
    var frameCount: Int64
    let sampleRate: Double
    let channelCount: Int
    var startError: Error?
    private let lock = NSLock()
    private var _startCount = 0

    var startCount: Int {
        lock.withLock { _startCount }
    }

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
        lock.withLock { _startCount += 1 }
        if let startError {
            throw startError
        }
    }

    func stop() {}
    func finish() throws {}
}
