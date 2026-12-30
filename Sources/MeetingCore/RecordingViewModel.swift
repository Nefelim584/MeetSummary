import Foundation
import Observation

@MainActor
@Observable
public final class RecordingViewModel {
    public var title: String {
        didSet {
            if !isUpdatingDefaultTitle {
                let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                hasCustomTitle = !trimmed.isEmpty && title != lastDefaultTitle
            }
        }
    }

    public private(set) var state: RecordingState = .idle
    public private(set) var levels = AudioLevels()
    public private(set) var elapsed: TimeInterval = 0
    public private(set) var errorMessage: String?
    public private(set) var warningMessage: String?
    public private(set) var activeMeeting: MeetingMetadata?
    public private(set) var lastMeeting: MeetingMetadata?
    public private(set) var autoDismissToken = 0
    public private(set) var microphoneStatus: MicrophoneAuthorization
    public private(set) var systemAudioStatus: SystemAudioAuthorization
    public private(set) var liveStatus: LiveCaptionStatus = .disabled
    public private(set) var liveSegments: [LiveCaptionSegment] = []
    public private(set) var liveMetrics = LiveCaptionMetrics.zero

    @ObservationIgnored private let session: RecordingSession
    @ObservationIgnored private let audioRetention: @MainActor () -> AudioRetentionPolicy
    @ObservationIgnored private let isLiveCaptionsEnabled: @MainActor () -> Bool
    @ObservationIgnored private let makeLiveService: (@Sendable () -> LiveCaptionService)?
    @ObservationIgnored private let liveModelsAvailable: @Sendable () -> Bool
    @ObservationIgnored private let currentMicrophoneStatus: @Sendable () -> MicrophoneAuthorization
    @ObservationIgnored private let currentSystemAudioStatus: @Sendable () -> SystemAudioAuthorization
    @ObservationIgnored private let now: @Sendable () -> Date

    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var liveEventTask: Task<Void, Never>?
    @ObservationIgnored private var liveStartTask: Task<Void, Never>?
    @ObservationIgnored private var liveService: LiveCaptionService?
    @ObservationIgnored private var timerTask: Task<Void, Never>?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var stopTask: Task<Void, Never>?
    @ObservationIgnored private var startedAt: Date?
    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private var isStopping = false
    @ObservationIgnored private var lastDefaultTitle: String
    @ObservationIgnored private var hasCustomTitle = false
    @ObservationIgnored private var isUpdatingDefaultTitle = false
    @ObservationIgnored private var pendingFinishedMeetingID: UUID?

    public init(
        session: RecordingSession,
        audioRetention: @escaping @MainActor () -> AudioRetentionPolicy = { .ephemeral },
        isLiveCaptionsEnabled: @escaping @MainActor () -> Bool = { false },
        makeLiveService: (@Sendable () -> LiveCaptionService)? = nil,
        liveModelsAvailable: @escaping @Sendable () -> Bool = { true },
        currentMicrophoneStatus: @escaping @Sendable () -> MicrophoneAuthorization = {
            MicrophonePermission.current()
        },
        currentSystemAudioStatus: @escaping @Sendable () -> SystemAudioAuthorization = {
            SystemAudioPermission.current()
        },
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.session = session
        self.audioRetention = audioRetention
        self.isLiveCaptionsEnabled = isLiveCaptionsEnabled
        self.makeLiveService = makeLiveService
        self.liveModelsAvailable = liveModelsAvailable
        self.currentMicrophoneStatus = currentMicrophoneStatus
        self.currentSystemAudioStatus = currentSystemAudioStatus
        self.now = now
        self.microphoneStatus = currentMicrophoneStatus()
        self.systemAudioStatus = currentSystemAudioStatus()
        let initialTitle = Self.defaultTitle(for: now())
        self.lastDefaultTitle = initialTitle
        self.title = initialTitle
        self.eventTask = Task { [weak self] in
            await self?.consumeEvents()
        }
    }

    public var isRecording: Bool {
        state == .recording
    }

    public var isBusy: Bool {
        isStarting || isStopping || state == .preparing || state == .stopping
    }

    public var canStart: Bool {
        !isRecording
            && !isBusy
            && microphoneStatus != .denied
            && microphoneStatus != .restricted
    }

    public static func defaultTitle(for date: Date) -> String {
        "Meeting \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    public func refreshPermissions() {
        microphoneStatus = currentMicrophoneStatus()
        systemAudioStatus = currentSystemAudioStatus()
    }

    /// Refreshes the default timestamped title before starting a new recording
    /// unless the user explicitly edited the title.
    public func prepareNewRecording() {
        guard !isRecording && !isBusy else { return }
        refreshDefaultTitleIfNeeded()
    }

    /// Returns the ID of the most recently finished meeting once, so closing
    /// the recording sheet without recording does not override selection.
    public func consumeFinishedMeetingID() -> UUID? {
        defer { pendingFinishedMeetingID = nil }
        return pendingFinishedMeetingID
    }

    public func start() {
        guard canStart else { return }
        _ = beginStart()
    }

    public func startAndWait() async {
        if let existing = startTask {
            await existing.value
            return
        }
        guard canStart else { return }
        await beginStart().value
    }

    public func stop() {
        guard (isRecording || session.state == .recording), !isStopping else { return }
        _ = beginStop()
    }

    public func cancel() {
        guard isRecording, !isStopping else { return }
        _ = beginStop(discard: true)
    }

    public func stopAndWait() async {
        if let existing = stopTask {
            await existing.value
            return
        }
        guard isRecording || session.state == .recording else { return }
        await beginStop().value
    }

    /// Waits for the live ASR engine to unload so offline processing can load
    /// its own copy without exceeding the memory budget.
    public func stopLiveCaptions() async {
        let startTask = liveStartTask
        liveStartTask = nil
        let service = liveService
        liveService = nil
        startTask?.cancel()
        if let service {
            await service.stop()
        }
        if let startTask {
            await startTask.value
            if let service {
                await service.stop()
            }
        }
    }

    private func beginStart() -> Task<Void, Never> {
        isStarting = true
        refreshDefaultTitleIfNeeded()
        errorMessage = nil
        warningMessage = nil
        elapsed = 0
        levels = AudioLevels()
        liveSegments = []
        liveMetrics = .zero
        liveEventTask?.cancel()
        liveEventTask = nil

        let liveEnabled = isLiveCaptionsEnabled()
        var liveAudio: RecordingSession.LiveAudioHandler?
        if liveEnabled {
            if liveModelsAvailable(), let makeLiveService {
                let service = makeLiveService()
                liveService = service
                liveStatus = .loading("Starting live captions…")
                consumeLiveEvents(service)
                liveStartTask = Task { await service.start() }
                liveAudio = { track, samples, sampleRate in
                    service.enqueue(track: track, samples: samples, sampleRate: sampleRate)
                }
            } else {
                liveStatus = .failed("Download the Parakeet models in onboarding first.")
            }
        } else {
            liveStatus = .disabled
        }

        let recordingTitle = title
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isStarting = false
                self.startTask = nil
            }
            do {
                self.activeMeeting = try await self.session.start(
                    title: recordingTitle,
                    audioRetention: self.audioRetention(),
                    liveAudio: liveAudio
                )
                self.applySessionState(self.session.state)
            } catch {
                self.activeMeeting = nil
                self.applySessionState(self.session.state)
                self.errorMessage = error.localizedDescription
                await self.stopLiveCaptions()
                if liveEnabled {
                    self.liveStatus = .failed(error.localizedDescription)
                }
            }
            self.microphoneStatus = self.currentMicrophoneStatus()
            self.systemAudioStatus = self.currentSystemAudioStatus()
        }
        startTask = task
        return task
    }

    private func beginStop(discard: Bool = false) -> Task<Void, Never> {
        isStopping = true
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isStopping = false
                self.stopTask = nil
            }
            do {
                if discard {
                    try self.session.cancel()
                    self.activeMeeting = nil
                    self.lastMeeting = nil
                    self.pendingFinishedMeetingID = nil
                    self.hasCustomTitle = false
                    self.applySessionState(self.session.state)
                    await self.stopLiveCaptions()
                    self.liveSegments = []
                    self.autoDismissToken += 1
                    return
                }
                let meeting = try self.session.stop()
                self.activeMeeting = nil
                self.lastMeeting = meeting
                self.pendingFinishedMeetingID = meeting.id
                self.elapsed = meeting.durationSeconds
                self.warningMessage = meeting.error
                self.hasCustomTitle = false
                self.applySessionState(self.session.state)
                await self.stopLiveCaptions()
                if meeting.error == nil {
                    self.autoDismissToken += 1
                }
            } catch {
                self.applySessionState(self.session.state)
                self.errorMessage = error.localizedDescription
                await self.stopLiveCaptions()
            }
        }
        stopTask = task
        return task
    }

    private func refreshDefaultTitleIfNeeded() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hasCustomTitle || trimmed.isEmpty else { return }
        let fresh = Self.defaultTitle(for: now())
        isUpdatingDefaultTitle = true
        lastDefaultTitle = fresh
        title = fresh
        hasCustomTitle = false
        isUpdatingDefaultTitle = false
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
            case .state:
                applySessionState(session.state)
            case .levels(let levels):
                self.levels = levels
            case .warning(let message):
                warningMessage = message
            }
        }
    }

    private func applySessionState(_ latest: RecordingState) {
        let previous = self.state
        self.state = latest
        if latest == .recording {
            if previous != .recording {
                startedAt = now()
                startTimer()
            }
        } else if latest != .preparing && latest != .stopping {
            timerTask?.cancel()
            timerTask = nil
            if latest == .finished, !isStopping, let active = activeMeeting {
                let reloaded = try? MeetingMetadataStore.load(
                    from: URL(fileURLWithPath: active.directory, isDirectory: true)
                )
                let finished = reloaded ?? active
                activeMeeting = nil
                lastMeeting = finished
                pendingFinishedMeetingID = finished.id
                elapsed = finished.durationSeconds
                hasCustomTitle = false
            }
            if (latest == .finished || latest == .failed),
               !isStarting,
               !isStopping,
               liveService != nil || liveStartTask != nil {
                Task { @MainActor [weak self] in
                    await self?.stopLiveCaptions()
                }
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
                self.elapsed = self.now().timeIntervalSince(startedAt)
            }
        }
    }
}
