import Foundation

public enum RecordingState: String, Codable, Sendable, Equatable {
    case idle
    case preparing
    case recording
    case stopping
    case finished
    case failed
}

public enum RecordingEvent: Sendable, Equatable {
    case state(RecordingState)
    case levels(AudioLevels)
    case warning(String)
}

public enum RecordingError: Error, LocalizedError, Sendable, Equatable {
    case invalidState(String)
    case microphonePermissionDenied
    case systemAudioPermissionDenied
    case insufficientDiskSpace(requiredBytes: Int64, availableBytes: Int64)
    case captureFailed(String)
    case metadataFailed(String)
    case writerFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidState(let message):
            return "Recording is not in a valid state: \(message)"
        case .microphonePermissionDenied:
            return "Microphone access is denied. Enable MeetSummary in System Settings → "
                + "Privacy & Security → Microphone."
        case .systemAudioPermissionDenied:
            return "System-audio access is denied. Enable MeetSummary in System Settings → "
                + "Privacy & Security → Screen & System Audio Recording."
        case .insufficientDiskSpace(let required, let available):
            return "Not enough free disk space: need \(Format.bytes(required)), "
                + "have \(Format.bytes(available))."
        case .captureFailed(let message):
            return "Audio capture failed: \(message)"
        case .metadataFailed(let message):
            return "Could not save meeting metadata: \(message)"
        case .writerFailed(let message):
            return "Could not finalize audio files: \(message)"
        }
    }
}

public final class RecordingSession: @unchecked Sendable {
    public typealias LiveAudioHandler = @Sendable (TrackKind, [Float], Double) -> Void

    public static let minimumFreeDiskBytes: Int64 = 1_073_741_824

    public let events: AsyncStream<RecordingEvent>

    private let continuation: AsyncStream<RecordingEvent>.Continuation
    private let paths: Paths
    private let micFactory: CaptureFactory
    private let systemFactory: CaptureFactory
    private let availableDiskBytes: @Sendable (URL) -> Int64?
    private let requestMicrophonePermission: @Sendable () async -> MicrophoneAuthorization
    private let requestSystemAudioPermission: @Sendable () async -> SystemAudioAuthorization
    private let controlQueue = DispatchQueue(
        label: "com.nefelim584.MeetSummary.recording-control",
        qos: .userInitiated
    )

    private let lock = NSLock()
    private let levelLock = NSLock()
    private var _state: RecordingState = .idle
    private var meeting: MeetingMetadata?
    private var directory: URL?
    private var micCapture: (any AudioCapturing)?
    private var systemCapture: (any AudioCapturing)?
    private var powerAssertion = PowerAssertion()
    private var micLevel: Float = 0
    private var systemLevel: Float = 0
    private var lastLevelEmit = Date.distantPast

    public var state: RecordingState {
        lock.lock()
        defer { lock.unlock() }
        return _state
    }

    public convenience init(paths: Paths) {
        self.init(
            paths: paths,
            micFactory: { url, callbacks in
                try MicrophoneCapture(
                    url: url,
                    levelHandler: callbacks.level,
                    interruptionHandler: callbacks.interruption,
                    samplesHandler: callbacks.samples
                )
            },
            systemFactory: { url, callbacks in
                SystemAudioCapture(
                    url: url,
                    levelHandler: callbacks.level,
                    interruptionHandler: callbacks.interruption,
                    samplesHandler: callbacks.samples
                )
            },
            availableDiskBytes: { url in
                (try? url.resourceValues(
                    forKeys: [.volumeAvailableCapacityForImportantUsageKey]
                ))?.volumeAvailableCapacityForImportantUsage
            },
            requestMicrophonePermission: {
                await MicrophonePermission.request()
            },
            requestSystemAudioPermission: {
                await SystemAudioPermission.request()
            }
        )
    }

    init(
        paths: Paths,
        micFactory: @escaping CaptureFactory,
        systemFactory: @escaping CaptureFactory,
        availableDiskBytes: @escaping @Sendable (URL) -> Int64?,
        requestMicrophonePermission: @escaping @Sendable () async -> MicrophoneAuthorization,
        requestSystemAudioPermission: @escaping @Sendable () async -> SystemAudioAuthorization
    ) {
        self.paths = paths
        self.micFactory = micFactory
        self.systemFactory = systemFactory
        self.availableDiskBytes = availableDiskBytes
        self.requestMicrophonePermission = requestMicrophonePermission
        self.requestSystemAudioPermission = requestSystemAudioPermission

        var streamContinuation: AsyncStream<RecordingEvent>.Continuation!
        self.events = AsyncStream(bufferingPolicy: .bufferingNewest(64)) {
            streamContinuation = $0
        }
        self.continuation = streamContinuation
    }

    deinit {
        continuation.finish()
    }

    public func start(
        title: String,
        liveAudio: LiveAudioHandler? = nil
    ) async throws -> MeetingMetadata {
        guard beginPreparing() else {
            throw RecordingError.invalidState("start requested while \(state.rawValue)")
        }

        do {
            guard await requestMicrophonePermission() == .authorized else {
                throw RecordingError.microphonePermissionDenied
            }
            guard await requestSystemAudioPermission() != .denied else {
                throw RecordingError.systemAudioPermissionDenied
            }

            let fileManager = FileManager.default
            try fileManager.createDirectory(
                at: paths.recordings,
                withIntermediateDirectories: true
            )
            let available = availableDiskBytes(paths.recordings) ?? 0
            guard available >= Self.minimumFreeDiskBytes else {
                throw RecordingError.insufficientDiskSpace(
                    requiredBytes: Self.minimumFreeDiskBytes,
                    availableBytes: available
                )
            }

            let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalTitle = normalizedTitle.isEmpty ? "Untitled meeting" : normalizedTitle
            let id = UUID()
            let meetingDirectory = paths.recordings.appendingPathComponent(
                id.uuidString,
                isDirectory: true
            )
            try fileManager.createDirectory(at: meetingDirectory, withIntermediateDirectories: true)

            let now = Date()
            let initial = MeetingMetadata(
                id: id,
                title: finalTitle,
                createdAt: now,
                updatedAt: now,
                macOSVersion: Self.macOSVersion,
                status: .recording,
                durationSeconds: 0,
                directory: meetingDirectory.path,
                tracks: []
            )
            try MeetingMetadataStore.write(initial, to: meetingDirectory)
            withStateLock {
                self.meeting = initial
                self.directory = meetingDirectory
            }

            let micLevelHandler: @Sendable (Float) -> Void = { [weak self] level in
                self?.reportLevel(.mic, level)
            }
            let systemLevelHandler: @Sendable (Float) -> Void = { [weak self] level in
                self?.reportLevel(.system, level)
            }
            let interruptionHandler: @Sendable (String) -> Void = { [weak self] message in
                self?.handleInterruption(message)
            }
            let micSamplesHandler: (@Sendable ([Float]) -> Void)?
            let systemSamplesHandler: (@Sendable ([Float]) -> Void)?
            if let liveAudio {
                micSamplesHandler = { samples in
                    liveAudio(.mic, samples, 48_000)
                }
                systemSamplesHandler = { samples in
                    liveAudio(.system, samples, 48_000)
                }
            } else {
                micSamplesHandler = nil
                systemSamplesHandler = nil
            }

            let micCallbacks = CaptureCallbacks(
                level: micLevelHandler,
                interruption: interruptionHandler,
                samples: micSamplesHandler
            )
            let systemCallbacks = CaptureCallbacks(
                level: systemLevelHandler,
                interruption: interruptionHandler,
                samples: systemSamplesHandler
            )

            let mic = try micFactory(
                meetingDirectory.appendingPathComponent(TrackKind.mic.fileName),
                micCallbacks
            )
            withStateLock { self.micCapture = mic }

            let system: any AudioCapturing
            do {
                system = try systemFactory(
                    meetingDirectory.appendingPathComponent(TrackKind.system.fileName),
                    systemCallbacks
                )
                withStateLock { self.systemCapture = system }
            } catch {
                try? mic.finish()
                throw error
            }

            try mic.start()
            do {
                try system.start()
            } catch {
                mic.stop()
                throw error
            }

            var active = initial
            active.updatedAt = Date()
            active.tracks = buildTracks(mic: mic, system: system)
            try MeetingMetadataStore.write(active, to: meetingDirectory)
            withStateLock { self.meeting = active }

            powerAssertion.begin()
            transition(to: .recording)
            return active
        } catch {
            let message = error.localizedDescription
            cleanupAfterFailedStart(errorMessage: message)
            transition(to: .failed)
            throw error
        }
    }

    public func stop() throws -> MeetingMetadata {
        try finishRecording(status: .finished, warning: nil)
    }

    public func cancel() {
        guard state == .recording else { return }
        do {
            _ = try finishRecording(status: .cancelled, warning: nil)
        } catch {
            Log.error(.capture, "cancel failed: \(error.localizedDescription)")
        }
    }

    public func stopForTermination() {
        guard state == .recording else { return }
        do {
            _ = try finishRecording(status: .finished, warning: nil)
        } catch {
            Log.error(.capture, "termination finalize failed: \(error.localizedDescription)")
        }
    }

    private func finishRecording(
        status: MeetingStatus,
        warning: String?
    ) throws -> MeetingMetadata {
        guard beginStopping() else {
            throw RecordingError.invalidState("stop requested while \(state.rawValue)")
        }

        lock.lock()
        let mic = micCapture
        let system = systemCapture
        let meeting = meeting
        let meetingDirectory = directory
        lock.unlock()

        mic?.stop()
        system?.stop()
        powerAssertion.end()

        var finishError: Error?
        if let mic {
            do {
                try mic.finish()
            } catch {
                finishError = error
            }
        }
        if let system {
            do {
                try system.finish()
            } catch {
                if finishError == nil {
                    finishError = error
                }
            }
        }

        guard let meeting, let meetingDirectory else {
            transition(to: .failed)
            throw RecordingError.invalidState("no active meeting")
        }

        let tracks = buildTracks(mic: mic, system: system)
        let duration = tracks.map(\.durationSeconds).max() ?? 0
        var updated = meeting
        updated.updatedAt = Date()
        updated.durationSeconds = duration
        updated.tracks = tracks
        updated.status = finishError == nil ? status : .failed
        updated.error = finishError?.localizedDescription ?? warning

        do {
            try MeetingMetadataStore.write(updated, to: meetingDirectory)
        } catch {
            lock.lock()
            self.micCapture = nil
            self.systemCapture = nil
            self.directory = nil
            lock.unlock()
            transition(to: .failed)
            throw RecordingError.metadataFailed(error.localizedDescription)
        }

        lock.lock()
        self.meeting = updated
        self.micCapture = nil
        self.systemCapture = nil
        self.directory = nil
        lock.unlock()

        if let finishError {
            transition(to: .failed)
            throw RecordingError.writerFailed(finishError.localizedDescription)
        }
        transition(to: .finished)
        return updated
    }

    private func cleanupAfterFailedStart(errorMessage: String) {
        lock.lock()
        let mic = micCapture
        let system = systemCapture
        let meeting = meeting
        let meetingDirectory = directory
        lock.unlock()

        mic?.stop()
        system?.stop()
        powerAssertion.end()

        var failedMeeting = meeting
        if var failedMeetingValue = failedMeeting, let meetingDirectory {
            failedMeetingValue.status = .failed
            failedMeetingValue.updatedAt = Date()
            failedMeetingValue.error = errorMessage
            failedMeetingValue.tracks = buildTracks(mic: mic, system: system)
            failedMeetingValue.durationSeconds = failedMeetingValue.tracks.map(\.durationSeconds).max() ?? 0
            try? MeetingMetadataStore.write(failedMeetingValue, to: meetingDirectory)
            failedMeeting = failedMeetingValue
        }

        lock.lock()
        self.meeting = failedMeeting
        self.micCapture = nil
        self.systemCapture = nil
        self.directory = nil
        lock.unlock()

        try? mic?.finish()
        try? system?.finish()
    }

    private func buildTracks(
        mic: (any AudioCapturing)?,
        system: (any AudioCapturing)?
    ) -> [AudioTrackMetadata] {
        let hostTimes = [mic?.firstHostTime, system?.firstHostTime].compactMap { $0 }
        let earliest = hostTimes.min()
        return [TrackKind.mic, .system].compactMap { kind in
            let capture = kind == .mic ? mic : system
            guard let capture else { return nil }
            let duration = capture.sampleRate > 0
                ? Double(capture.frameCount) / capture.sampleRate
                : 0
            return AudioTrackMetadata(
                kind: kind,
                fileName: kind.fileName,
                sampleRate: capture.sampleRate,
                channelCount: capture.channelCount,
                durationSeconds: duration,
                firstHostTime: capture.firstHostTime,
                startOffsetSeconds: HostTime.offsetSeconds(
                    capture.firstHostTime,
                    relativeTo: earliest
                )
            )
        }
    }

    private func reportLevel(_ kind: TrackKind, _ level: Float) {
        lock.lock()
        let isRecording = _state == .recording
        lock.unlock()
        guard isRecording else { return }

        let clamped = min(max(level, 0), 1)
        levelLock.lock()
        switch kind {
        case .mic: micLevel = clamped
        case .system: systemLevel = clamped
        }
        let now = Date()
        let shouldEmit = now.timeIntervalSince(lastLevelEmit) >= 0.1
        let levels = AudioLevels(mic: micLevel, system: systemLevel)
        if shouldEmit {
            lastLevelEmit = now
        }
        levelLock.unlock()

        if shouldEmit {
            continuation.yield(.levels(levels))
        }
    }

    private func handleInterruption(_ message: String) {
        controlQueue.async { [weak self] in
            guard let self else { return }
            self.continuation.yield(.warning(message))
            guard self.state == .recording else { return }
            do {
                _ = try self.finishRecording(status: .finished, warning: message)
            } catch {
                Log.error(.capture, "interruption stop failed: \(error.localizedDescription)")
            }
        }
    }

    private func beginPreparing() -> Bool {
        lock.lock()
        guard _state == .idle || _state == .finished || _state == .failed else {
            lock.unlock()
            return false
        }
        _state = .preparing
        meeting = nil
        directory = nil
        micCapture = nil
        systemCapture = nil
        lock.unlock()
        continuation.yield(.state(.preparing))
        return true
    }

    private func beginStopping() -> Bool {
        lock.lock()
        guard _state == .recording else {
            lock.unlock()
            return false
        }
        _state = .stopping
        lock.unlock()
        continuation.yield(.state(.stopping))
        return true
    }

    private func transition(to state: RecordingState) {
        lock.lock()
        _state = state
        lock.unlock()
        continuation.yield(.state(state))
    }

    private func withStateLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private static var macOSVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }
}
