import ArgumentParser
import Foundation
import MeetingCore

enum TranscriptFormat: String, CaseIterable, ExpressibleByArgument {
    case txt
    case json
}

struct TranscriptCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "transcript",
        abstract: "Print a saved transcript."
    )

    @Argument(help: "Meeting ID or unique prefix.")
    var meetingID: String

    @Option(name: .long, help: "Output format: txt or json.")
    var format: TranscriptFormat = .txt

    func run() throws {
        let config = AppConfig.live()
        do {
            let meeting = try MeetingMetadataStore.find(
                prefix: meetingID,
                in: config.paths.recordings
            )
            let transcript = try TranscriptStore.load(
                from: URL(fileURLWithPath: meeting.directory, isDirectory: true)
            )
            let registry = SpeakerStore.loadIfPresent(
                from: URL(fileURLWithPath: meeting.directory, isDirectory: true)
            )
            let speakerNames = Dictionary(
                uniqueKeysWithValues: (registry?.speakers ?? []).map {
                    ($0.id, $0.displayName)
                }
            )

            if format == .json {
                CLIOutput.printData(try TranscriptStore.encode(transcript))
                return
            }

            let segments = transcript.tracks
                .flatMap { track in track.segments.map { (track.kind, $0) } }
                .sorted { $0.1.startTime < $1.1.startTime }

            guard !segments.isEmpty else {
                print("No speech transcribed.")
                return
            }

            for (kind, segment) in segments {
                let fallback = kind == .mic ? "me" : "them"
                let speakerID = segment.speaker ?? fallback
                let label = speakerNames[speakerID]
                    ?? SpeakerStore.defaultDisplayName(for: speakerID)
                var marker = ""
                if segment.warnings.contains(where: {
                    $0.kind == .lowConfidence || $0.kind == .speakerUncertain
                }) {
                    marker += " [low confidence]"
                }
                if segment.warnings.contains(where: { $0.kind == .speakerOverlap }) {
                    marker += " [overlap]"
                }
                print("[\(timestamp(segment.startTime))] \(label): \(segment.text)\(marker)")
            }

            if transcript.warnings.contains(where: { $0.kind == .echoSuspected }) {
                print("Warning: microphone track may contain duplicated system audio.")
            }
        } catch {
            CLIOutput.printError(error.localizedDescription)
            throw ExitCode.failure
        }
    }

    private func timestamp(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
    }
}
