import Foundation
import MeetingCore
import Observation

@MainActor
@Observable
final class RecordingViewModel {
    var title: String
    private(set) var state: RecordingState = .idle
    private(set) var levels = AudioLevels()
    private(set) var elapsed: TimeInterval = 0
    private(set) var errorMessage: String?
    private(set) var warningMessage: String?
    private(set) var lastMeeting: MeetingMetadata?
    private(set) var microphoneStatus = MicrophonePermission.current()
    private(set) var systemAudioStatus = SystemAudioPermission.current()

    private let session: RecordingSession
    private var eventTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    private var startedAt: Date?

    init(session: RecordingSession) {
        self.session = session
        self.title = "Meeting \(Date.now.formatted(date: .abbreviated, time: .shortened))"
        self.eventTask = Task { [weak self] in
            await self?.consumeEvents()
        }
    }

    var isRecording: Bool {
        state == .recording
    }

    var isBusy: Bool {
        state == .preparing || state == .stopping
    }

    var canStart: Bool {
        !isRecording
            && !isBusy
            && microphoneStatus != .denied
            && microphoneStatus != .restricted
    }

    func refreshPermissions() {
        microphoneStatus = MicrophonePermission.current()
        systemAudioStatus = SystemAudioPermission.current()
    }

    func start() {
        guard canStart else { return }
        errorMessage = nil
        warningMessage = nil
        elapsed = 0
        levels = AudioLevels()
        Task {
            do {
                lastMeeting = try await session.start(title: title)
            } catch {
                errorMessage = error.localizedDescription
            }
            microphoneStatus = MicrophonePermission.current()
            systemAudioStatus = SystemAudioPermission.current()
        }
    }

    func stop() {
        guard isRecording else { return }
        Task {
            do {
                let meeting = try session.stop()
                lastMeeting = meeting
                elapsed = meeting.durationSeconds
                warningMessage = meeting.error
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func consumeEvents() async {
        for await event in session.events {
            switch event {
            case .state(let state):
                self.state = state
                if state == .recording {
                    startedAt = Date()
                    startTimer()
                } else if state != .preparing && state != .stopping {
                    timerTask?.cancel()
                }
            case .levels(let levels):
                self.levels = levels
            case .warning(let message):
                warningMessage = message
            }
        }
    }

    private func startTimer() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard
                    let self,
                    let startedAt = self.startedAt,
                    self.state == .recording
                else {
                    return
                }
                self.elapsed = Date().timeIntervalSince(startedAt)
            }
        }
    }
}
