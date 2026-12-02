import AVFoundation
import Foundation
import MeetingCore
import Observation

@MainActor
@Observable
final class AudioPlaybackModel {
    private(set) var isPlaying = false
    private(set) var errorMessage: String?

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var resetTask: Task<Void, Never>?

    func play(meeting: MeetingMetadata, at time: TimeInterval) {
        stop()
        let directory = URL(fileURLWithPath: meeting.directory, isDirectory: true)
        let candidates: [(TrackKind, URL)] = [
            (.system, directory.appendingPathComponent("system.wav")),
            (.mic, directory.appendingPathComponent("mic.wav")),
        ]
        guard let (kind, url) = candidates.first(where: {
            FileManager.default.fileExists(atPath: $0.1.path)
        }) else {
            errorMessage = "No playable audio track is available."
            return
        }
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            let offset = meeting.track(kind)?.startOffsetSeconds ?? 0
            player.currentTime = max(0, min(time - offset, max(0, player.duration - 0.1)))
            player.prepareToPlay()
            guard player.play() else {
                errorMessage = "Could not start audio playback."
                return
            }
            self.player = player
            isPlaying = true
            let remaining = max(0.1, player.duration - player.currentTime)
            resetTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(remaining))
                guard !Task.isCancelled else { return }
                self?.isPlaying = false
            }
        } catch {
            errorMessage = "Could not open audio: \(error.localizedDescription)"
        }
    }

    func stop() {
        resetTask?.cancel()
        player?.stop()
        player = nil
        isPlaying = false
    }
}
