import ArgumentParser
import Foundation
import MeetingCore

enum TrackSelection: String, CaseIterable, ExpressibleByArgument {
    case mic
    case system
    case all

    var kinds: Set<TrackKind> {
        switch self {
        case .mic: return [.mic]
        case .system: return [.system]
        case .all: return Set(TrackKind.allCases)
        }
    }
}

struct TranscribeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "transcribe",
        abstract: "Transcribe a meeting with the local Parakeet model."
    )

    @Argument(help: "Meeting ID or unique prefix.")
    var meetingID: String

    @Option(name: .long, help: "Track to transcribe: mic, system, or all.")
    var track: TrackSelection = .all

    @Flag(name: .long, help: "Ignore the transcript cache.")
    var force = false

    @Flag(name: .long, help: "Print the resulting transcript JSON.")
    var json = false

    @Flag(name: .long, help: "Run speaker diarization after transcription.")
    var diarize = false

    @Flag(
        name: .customLong("diarize-mic"),
        help: "Diarize the microphone track too (in-person meetings)."
    )
    var diarizeMic = false

    @Flag(
        name: .customLong("one-to-one"),
        help: "Fast path: label mic as me and system as them, no diarizer."
    )
    var oneToOne = false

    func run() async throws {
        let config = AppConfig.live()
        Logging.bootstrap(paths: config.paths)

        do {
            if oneToOne && diarizeMic {
                throw DiarizationServiceError.conflictingOptions
            }
            let meeting = try MeetingMetadataStore.find(
                prefix: meetingID,
                in: config.paths.recordings
            )
            Log.info(.asr, "transcribing meeting \(meeting.id.uuidString), track \(track.rawValue)")

            let progress: @Sendable (String) -> Void = { message in
                CLIOutput.printProgress(message)
            }
            var retainTracks: Set<TrackKind> = []
            if (diarize || diarizeMic) && !oneToOne {
                retainTracks.insert(.system)
                if diarizeMic {
                    retainTracks.insert(.mic)
                }
            }

            let service = TranscriptionService(paths: config.paths)
            let result = try await service.transcribe(
                meeting: meeting,
                tracks: track.kinds,
                force: force,
                retainAudioTracks: retainTracks,
                progress: progress
            )

            var transcript = result.transcript
            var diarization: DiarizationOutcome?
            if diarize || diarizeMic || oneToOne {
                Log.info(.diarization, "diarizing meeting \(meeting.id.uuidString)")
                diarization = try await DiarizationService(paths: config.paths).diarize(
                    meeting: meeting,
                    transcript: transcript,
                    options: DiarizationOptions(
                        diarizeMic: diarizeMic,
                        oneToOne: oneToOne
                    ),
                    preloadedAudio: result.retainedAudio,
                    progress: progress
                )
                transcript = diarization?.transcript ?? transcript
            }

            do {
                try refreshLibraryAndNotes(meeting: meeting, paths: config.paths)
            } catch {
                CLIOutput.printError("warning: could not refresh library notes: \(error.localizedDescription)")
            }

            if json {
                CLIOutput.printData(try TranscriptStore.encode(transcript))
                return
            }

            print("Meeting:    \(meeting.title)")
            print("Transcript: \(result.transcriptURL.path)")
            for track in transcript.tracks {
                let cached = track.cached ? " (cache)" : ""
                print(
                    "  \(track.kind.displayName): \(track.segments.count) segments, "
                        + "\(Format.seconds(track.durationSeconds)), "
                        + "language \(track.language ?? "unknown")\(cached)"
                )
            }
            let metrics = transcript.metrics
            print("Model load: \(Format.seconds(metrics.modelLoadSeconds))")
            print(
                "Processing: \(Format.seconds(metrics.processingSeconds)) "
                    + "(RTF \(String(format: "%.2f", metrics.realTimeFactor)))"
            )
            print("Wall time:  \(Format.seconds(metrics.wallTimeSeconds))")
            if let peak = metrics.peakMemoryBytes {
                print("Peak memory: \(Format.bytes(Int64(peak)))")
            }
            print("Cache:      \(metrics.cacheHits) hit(s), \(metrics.cacheMisses) miss(es)")
            if let diarization {
                print("Diarization model load: \(Format.seconds(diarization.modelLoadSeconds))")
                print("Diarization time:       \(Format.seconds(diarization.processingSeconds))")
                printSpeakerSummary(diarization)
            }
        } catch {
            CLIOutput.printError(error.localizedDescription)
            throw ExitCode.failure
        }
    }
}
