import AVFoundation
import Foundation
import MeetingCore
import Observation

@MainActor
@Observable
public final class AudioPlaybackModel {
    public private(set) var isPlaying = false
    public private(set) var activeTrack: TrackKind?
    public private(set) var errorMessage: String?

    @ObservationIgnored private var activePlayer: ActivePlayer?

    public init() {}

    public static func resolveTrack(
        meeting: MeetingMetadata,
        preferredTrack: TrackKind?,
        fileManager: FileManager = .default
    ) -> (kind: TrackKind, url: URL)? {
        guard !meeting.audioDeleted else { return nil }
        let directory = meeting.resolvedDirectory()
        let orderedTracks: [TrackKind]
        if let preferredTrack {
            let fallback: TrackKind = preferredTrack == .mic ? .system : .mic
            orderedTracks = [preferredTrack, fallback]
        } else {
            orderedTracks = [.system, .mic]
        }

        let candidates = orderedTracks.map { kind -> (TrackKind, URL) in
            let fileName = meeting.track(kind)?.fileName ?? kind.fileName
            return (kind, directory.appendingPathComponent(fileName))
        }

        return candidates.first(where: { fileManager.fileExists(atPath: $0.1.path) })
    }

    public func play(
        meeting: MeetingMetadata,
        track preferredTrack: TrackKind? = nil,
        at time: TimeInterval
    ) {
        stop()
        errorMessage = nil

        guard let (kind, url) = Self.resolveTrack(
            meeting: meeting,
            preferredTrack: preferredTrack
        ) else {
            errorMessage = "No playable audio track is available."
            return
        }

        do {
            let player = try AVAudioPlayer(contentsOf: url)
            let proxy = PlaybackDelegateProxy(
                onFinish: { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.handlePlaybackEnded()
                    }
                },
                onDecodeError: { [weak self] message in
                    Task { @MainActor [weak self] in
                        self?.handlePlaybackEnded()
                        self?.errorMessage = "Audio playback error: \(message)"
                    }
                }
            )
            player.delegate = proxy
            let offset = meeting.track(kind)?.startOffsetSeconds ?? 0
            player.currentTime = max(0, min(time - offset, max(0, player.duration - 0.1)))
            player.prepareToPlay()
            guard player.play() else {
                errorMessage = "Could not start audio playback."
                return
            }
            self.activePlayer = ActivePlayer(player: player, proxy: proxy)
            self.activeTrack = kind
            isPlaying = true
        } catch {
            errorMessage = "Could not open audio: \(error.localizedDescription)"
        }
    }

    public func stop() {
        activePlayer?.stop()
        activePlayer = nil
        activeTrack = nil
        isPlaying = false
    }

    private func handlePlaybackEnded() {
        activePlayer?.stop()
        activePlayer = nil
        activeTrack = nil
        isPlaying = false
    }
}

private final class ActivePlayer {
    let player: AVAudioPlayer
    let proxy: PlaybackDelegateProxy

    init(player: AVAudioPlayer, proxy: PlaybackDelegateProxy) {
        self.player = player
        self.proxy = proxy
    }

    func stop() {
        player.delegate = nil
        player.stop()
    }

    deinit {
        player.delegate = nil
        player.stop()
    }
}

private final class PlaybackDelegateProxy: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    private let onFinish: @Sendable () -> Void
    private let onDecodeError: @Sendable (String) -> Void

    init(
        onFinish: @escaping @Sendable () -> Void,
        onDecodeError: @escaping @Sendable (String) -> Void
    ) {
        self.onFinish = onFinish
        self.onDecodeError = onDecodeError
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        onFinish()
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        onDecodeError(error?.localizedDescription ?? "decode error")
    }
}
