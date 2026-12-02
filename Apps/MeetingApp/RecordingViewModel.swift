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
    private(set) var liveStatus: LiveCaptionStatus = .disabled
    private(set) var liveSegments: [LiveCaptionSegment] = []
    private(set) var liveMetrics = LiveCaptionMetrics.zero

    private let session: RecordingSession
    private let settings: AppSettings?
    private let makeLiveService: (@Sendable () -> LiveCaptionService)?
    private let liveModelsAvailable: @Sendable () -> Bool
    private var eventTask: Task<Void, Never>?
    private var liveEventTask: Task<Void, Never>?
    private var liveService: LiveCaptionService?
    private var timerTask: Task<Void, Never>?
    private var startedAt: Date?

    init(
        session: RecordingSession,
        settings: AppSettings? = nil,
        makeLiveService: (@Sendable () -> LiveCaptionService)? = nil,
        liveModelsAvailable: @escaping @Sendable () -> Bool = { true }
    ) {
        self.session = session
        self.settings = settings
        self.makeLiveService = makeLiveService
        self.liveModelsAvailable = liveModelsAvailable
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
        liveSegments = []
        liveMetrics = .zero
        liveEventTask?.cancel()
        liveEventTask = nil

        var liveAudio: RecordingSession.LiveAudioHandler?
        if settings?.liveCaptionsEnabled == true {
            if liveModelsAvailable(), let makeLiveService {
                let service = makeLiveService()
                liveService = service
                liveStatus = .loading("Starting live captions…")
                consumeLiveEvents(service)
                Task { await service.start() }
                liveAudio = { track, samples, sampleRate in
                    service.enqueue(track: track, samples: samples, sampleRate: sampleRate)
                }
            } else {
                liveStatus = .failed("Download the Parakeet models in onboarding first.")
            }
        } else {
            liveStatus = .disabled
        }

        Task {
            do {
                lastMeeting = try await session.start(title: title, liveAudio: liveAudio)
            } catch {
                errorMessage = error.localizedDescription
                await stopLiveCaptions()
                liveStatus = .failed(error.localizedDescription)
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
            await stopLiveCaptions()
        }
    }

    /// Waits for the live ASR engine to unload so offline processing can load
    /// its own copy without exceeding the memory budget.
    func stopLiveCaptions() async {
        guard let service = liveService else { return }
        liveService = nil
        await service.stop()
    }

    private func consumeLiveEvents(_ service: LiveCaptionService) {
        liveEventTask = Task { [weak self] in
            for await event in service.events {
                guard let self else { return }
                self.applyLiveEvent(event)
            }
        }
    }

    private func applyLiveEvent(_ event: LiveCaptionEvent) {
        switch event {
        case .status(let status):
            liveStatus = status
        case .metrics(let metrics):
            liveMetrics = metrics
        case .warning(let message):
            warningMessage = message
        case .segment(let segment):
            if segment.isFinal {
                liveSegments.removeAll { $0.track == segment.track && !$0.isFinal }
                if let index = liveSegments.firstIndex(where: { $0.id == segment.id }) {
                    liveSegments[index] = segment
                } else {
                    liveSegments.append(segment)
                }
            } else {
                liveSegments.removeAll { $0.track == segment.track && !$0.isFinal }
                liveSegments.append(segment)
            }
            if liveSegments.count > 200 {
                liveSegments.removeFirst(liveSegments.count - 200)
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
