import ArgumentParser
import Foundation
import MeetingCore

struct DiarizeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "diarize",
        abstract: "Assign speaker labels to an existing transcript."
    )

    @Argument(help: "Meeting ID or unique prefix.")
    var meetingID: String

    @Flag(name: .customLong("diarize-mic"), help: "Diarize the microphone track too (in-person meetings).")
    var diarizeMic = false

    @Flag(name: .customLong("one-to-one"), help: "Fast path: label mic as me and system as them, no diarizer.")
    var oneToOne = false

    @Flag(name: .long, help: "Print the resulting transcript JSON.")
    var json = false

    func run() async throws {
        let config = AppConfig.live()
        Logging.bootstrap(paths: config.paths)

        do {
            let meeting = try MeetingMetadataStore.find(
                prefix: meetingID,
                in: config.paths.recordings
            )
            let directory = URL(fileURLWithPath: meeting.directory, isDirectory: true)
            let transcript = try TranscriptStore.load(from: directory)
            let options = DiarizationOptions(
                diarizeMic: diarizeMic,
                oneToOne: oneToOne
            )
            let progress: @Sendable (String) -> Void = { message in
                CLIOutput.printProgress(message)
            }
            let outcome = try await DiarizationService(paths: config.paths).diarize(
                meeting: meeting,
                transcript: transcript,
                options: options,
                progress: progress
            )
            do {
                try refreshLibraryAndNotes(meeting: meeting, paths: config.paths)
            } catch {
                CLIOutput.printError("warning: could not refresh library notes: \(error.localizedDescription)")
            }

            if json {
                CLIOutput.printData(try TranscriptStore.encode(outcome.transcript))
                return
            }

            print("Meeting: \(meeting.title)")
            print("Transcript: \(directory.appendingPathComponent(TranscriptStore.fileName).path)")
            print("Model load: \(Format.seconds(outcome.modelLoadSeconds))")
            print("Diarization: \(Format.seconds(outcome.processingSeconds))")
            printSpeakerSummary(outcome)
        } catch {
            CLIOutput.printError(error.localizedDescription)
            throw ExitCode.failure
        }
    }
}

func printSpeakerSummary(_ outcome: DiarizationOutcome) {
    guard !outcome.stats.isEmpty else {
        print("Speakers: none")
        return
    }
    print("Speakers:")
    for stat in outcome.stats {
        let name = outcome.registry.speaker(stat.speakerID)?.displayName
            ?? SpeakerStore.defaultDisplayName(for: stat.speakerID)
        print(
            "  \(stat.speakerID) (\(name)): "
                + "\(Format.seconds(stat.talkTimeSeconds)), "
                + "\(stat.turns) turns, \(stat.wordCount) words"
        )
    }
}
