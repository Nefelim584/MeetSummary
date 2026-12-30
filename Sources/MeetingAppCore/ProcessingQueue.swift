import Foundation
import MeetingCore
import Observation

@MainActor
@Observable
public final class ProcessingQueue {
    public private(set) var isRunning = false
    public private(set) var currentMeetingID: UUID?
    public private(set) var stage = ""
    public private(set) var progress = 0.0
    public private(set) var elapsed: TimeInterval = 0
    public private(set) var errorMessage: String?
    public private(set) var lastFailedMeetingID: UUID?
    public private(set) var pendingCount = 0

    @ObservationIgnored private var pending: [UUID] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var worker: (@MainActor (UUID) async throws -> Void)?
    @ObservationIgnored private var startedAt: Date?
    @ObservationIgnored private var timerTask: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64 = 0

    public init() {}

    public func configure(worker: @escaping @MainActor (UUID) async throws -> Void) {
        self.worker = worker
    }

    public func enqueue(_ meetingID: UUID) {
        guard worker != nil else { return }
        if currentMeetingID == meetingID || pending.contains(meetingID) {
            return
        }
        pending.append(meetingID)
        pendingCount = pending.count
        startNextIfNeeded()
    }

    public func update(stage: String, progress: Double) {
        guard isRunning else { return }
        self.stage = stage
        self.progress = min(max(progress, 0), 1)
    }

    public func retryLastFailure() {
        guard let lastFailedMeetingID else { return }
        errorMessage = nil
        enqueue(lastFailedMeetingID)
    }

    public func clearError() {
        errorMessage = nil
    }

    @discardableResult
    public func cancel() -> Task<Void, Never>? {
        generation &+= 1
        let cancelled = task
        cancelled?.cancel()
        task = nil
        pending.removeAll()
        pendingCount = 0
        timerTask?.cancel()
        timerTask = nil
        stage = "Cancelled"
        progress = 0
        isRunning = false
        currentMeetingID = nil
        return cancelled
    }

    private func startNextIfNeeded() {
        guard task == nil, let worker, !pending.isEmpty else { return }
        generation &+= 1
        let activeGeneration = generation
        let meetingID = pending.removeFirst()
        pendingCount = pending.count
        currentMeetingID = meetingID
        isRunning = true
        errorMessage = nil
        stage = "Preparing…"
        progress = 0.02
        startedAt = Date()
        elapsed = 0
        startTimer(for: activeGeneration)

        task = Task { [weak self] in
            guard let self else { return }
            var completedSuccessfully = false
            do {
                try await worker(meetingID)
                guard self.generation == activeGeneration else { return }
                if !Task.isCancelled {
                    self.stage = "Complete"
                    self.progress = 1
                    completedSuccessfully = true
                }
            } catch is CancellationError {
                guard self.generation == activeGeneration else { return }
                self.stage = "Cancelled"
                self.progress = 0
            } catch {
                guard self.generation == activeGeneration else { return }
                self.errorMessage = error.localizedDescription
                self.lastFailedMeetingID = meetingID
                self.stage = "Failed"
                self.progress = 0
                Log.error(.app, "processing failed: \(error.localizedDescription)")
            }

            guard self.generation == activeGeneration else { return }
            self.timerTask?.cancel()
            self.timerTask = nil
            self.task = nil
            self.isRunning = false
            self.currentMeetingID = nil
            if !completedSuccessfully {
                self.progress = 0
            }
            self.startNextIfNeeded()
        }
    }

    private func startTimer(for activeGeneration: UInt64) {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self,
                      self.generation == activeGeneration,
                      let startedAt = self.startedAt,
                      self.isRunning
                else { return }
                self.elapsed = Date().timeIntervalSince(startedAt)
            }
        }
    }
}
