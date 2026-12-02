import Foundation
import MeetingCore
import Observation

@MainActor
@Observable
final class ProcessingQueue {
    private(set) var isRunning = false
    private(set) var currentMeetingID: UUID?
    private(set) var stage = ""
    private(set) var progress = 0.0
    private(set) var elapsed: TimeInterval = 0
    private(set) var errorMessage: String?
    private(set) var lastFailedMeetingID: UUID?
    private(set) var pendingCount = 0

    @ObservationIgnored private var pending: [UUID] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var worker: (@MainActor (UUID) async throws -> Void)?
    @ObservationIgnored private var startedAt: Date?
    @ObservationIgnored private var timerTask: Task<Void, Never>?

    func configure(worker: @escaping @MainActor (UUID) async throws -> Void) {
        self.worker = worker
    }

    func enqueue(_ meetingID: UUID) {
        guard worker != nil else { return }
        if currentMeetingID == meetingID || pending.contains(meetingID) {
            return
        }
        pending.append(meetingID)
        pendingCount = pending.count
        startNextIfNeeded()
    }

    func update(stage: String, progress: Double) {
        self.stage = stage
        self.progress = min(max(progress, 0), 1)
    }

    func retryLastFailure() {
        guard let lastFailedMeetingID else { return }
        errorMessage = nil
        enqueue(lastFailedMeetingID)
    }

    func clearError() {
        errorMessage = nil
    }

    func cancel() {
        task?.cancel()
        pending.removeAll()
        pendingCount = 0
        timerTask?.cancel()
        stage = "Cancelled"
        progress = 0
        isRunning = false
        currentMeetingID = nil
    }

    private func startNextIfNeeded() {
        guard task == nil, let worker, !pending.isEmpty else { return }
        let meetingID = pending.removeFirst()
        pendingCount = pending.count
        currentMeetingID = meetingID
        isRunning = true
        errorMessage = nil
        stage = "Preparing…"
        progress = 0.02
        startedAt = Date()
        elapsed = 0
        startTimer()

        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await worker(meetingID)
                if !Task.isCancelled {
                    self.stage = "Complete"
                    self.progress = 1
                }
            } catch is CancellationError {
                self.stage = "Cancelled"
            } catch {
                self.errorMessage = error.localizedDescription
                self.lastFailedMeetingID = meetingID
                self.stage = "Failed"
                Log.error(.app, "processing failed: \(error.localizedDescription)")
            }
            self.timerTask?.cancel()
            self.task = nil
            self.isRunning = false
            self.currentMeetingID = nil
            self.progress = 0
            self.startNextIfNeeded()
        }
    }

    private func startTimer() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, let startedAt = self.startedAt, self.isRunning else { return }
                self.elapsed = Date().timeIntervalSince(startedAt)
            }
        }
    }
}
