import ArgumentParser
import Foundation
import MeetingCore

struct ListCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List meetings from the local library."
    )

    @Flag(name: .long, help: "Print JSON.")
    var json = false

    @Option(name: .long, help: "Maximum number of meetings.")
    var limit: Int?

    func run() throws {
        let config = AppConfig.live()
        Logging.bootstrap(paths: config.paths)
        do {
            let library = try openMeetingLibrary(config: config)
            let meetings = try library.meetings(limit: limit)
            if json {
                try CLIOutput.printJSON(meetings)
                return
            }

            guard !meetings.isEmpty else {
                print("No meetings in \(config.paths.recordings.path)")
                return
            }

            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            print("ID".padded(36) + "  " + "CREATED".padded(16) + "  "
                + "DURATION".padded(9) + "  " + "PROCESSING".padded(12) + "  "
                + "PARTICIPANTS".padded(24) + "  TITLE")
            for meeting in meetings {
                let participants = meeting.participants.isEmpty
                    ? "-"
                    : meeting.participants.joined(separator: ", ")
                let title = meeting.title.count > 44
                    ? String(meeting.title.prefix(43)) + "…"
                    : meeting.title
                print(
                    meeting.id.uuidString.padded(36) + "  "
                        + formatter.string(from: meeting.createdAt).padded(16) + "  "
                        + Format.duration(meeting.durationSeconds).padded(9) + "  "
                        + meeting.processingStatus.padded(12) + "  "
                        + participants.padded(24) + "  "
                        + title
                )
            }
        } catch {
            CLIOutput.printError(error.localizedDescription)
            throw ExitCode.failure
        }
    }
}

struct ShowCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "show",
        abstract: "Show one meeting from the local library."
    )

    @Argument(help: "Meeting ID or unique prefix.")
    var id: String

    @Flag(name: .long, help: "Print JSON.")
    var json = false

    func run() throws {
        let config = AppConfig.live()
        Logging.bootstrap(paths: config.paths)
        do {
            let library = try openMeetingLibrary(config: config)
            let meeting = try library.find(prefix: id)
            if json {
                try CLIOutput.printJSON(meeting)
                return
            }

            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            print("Title:       \(meeting.title)")
            print("ID:          \(meeting.id.uuidString)")
            print("Created:     \(formatter.string(from: meeting.createdAt))")
            print("Updated:     \(formatter.string(from: meeting.updatedAt))")
            print("Duration:    \(Format.duration(meeting.durationSeconds))")
            print("Status:      \(meeting.status.rawValue)")
            print("Processing:  \(meeting.processingStatus)")
            print("Directory:   \(meeting.directory)")
            print("Participants: \(meeting.participants.isEmpty ? "-" : meeting.participants.joined(separator: ", "))")
            if let error = meeting.error {
                print("Error:       \(error)")
            }
            if let asr = meeting.asrVersion {
                print("ASR:         \(asr)")
            }
            if let diarization = meeting.diarizationVersion {
                print("Diarization: \(diarization)")
            }
            if let llm = meeting.llmVersion {
                print("LLM:         \(llm)")
            }

            if !meeting.tracks.isEmpty {
                print("Tracks:")
                for track in meeting.tracks {
                    print(
                        "  \(track.kind.displayName) (\(track.fileName)): "
                            + "\(Int(track.sampleRate)) Hz, \(track.channelCount) ch, "
                            + "\(Format.duration(track.durationSeconds))"
                    )
                }
            }
            if !meeting.speakers.isEmpty {
                print("Speakers:")
                for speaker in meeting.speakers {
                    let name = speaker.displayName.isEmpty
                        ? SpeakerStore.defaultDisplayName(for: speaker.id)
                        : speaker.displayName
                    print("  \(speaker.id) (\(name))\(speaker.track.map { ", \($0.displayName)" } ?? "")")
                }
            }
            if !meeting.artifacts.isEmpty {
                print("Artifacts:")
                for artifact in meeting.artifacts {
                    let path = artifact.path ?? "-"
                    print("  \(artifact.kind.rawValue): \(artifact.status) \(path)")
                }
            }
        } catch {
            CLIOutput.printError(error.localizedDescription)
            throw ExitCode.failure
        }
    }
}

struct ExportReport: Codable {
    var meetingID: UUID
    var notesPath: String
    var exportPath: String
    var deletedAudio: [String]
}

struct ExportCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "export",
        abstract: "Export a meeting to Obsidian Markdown."
    )

    @Argument(help: "Meeting ID or unique prefix.")
    var id: String

    @Option(name: .long, help: "Exact output path instead of the configured vault.")
    var output: String?

    @Flag(name: .customLong("delete-audio"), help: "Delete track WAV files after a successful export.")
    var deleteAudio = false

    @Flag(name: .customLong("no-reveal"), help: "Do not reveal the exported file in Finder.")
    var noReveal = false

    @Flag(name: .long, help: "Print JSON.")
    var json = false

    func run() throws {
        let config = AppConfig.live()
        Logging.bootstrap(paths: config.paths)
        do {
            let library = try openMeetingLibrary(config: config)
            let record = try library.find(prefix: id)
            let meeting = try MeetingMetadataStore.load(
                id: record.id,
                in: config.paths.recordings
            )
            let outputURL = output.map { raw -> URL in
                URL(
                    fileURLWithPath: NSString(string: raw).expandingTildeInPath,
                    isDirectory: false
                )
            }
            let result = try MeetingExportService.export(
                meeting: meeting,
                library: library,
                options: MeetingExportOptions(
                    vaultDirectory: config.paths.vault,
                    outputURL: outputURL,
                    deleteAudio: deleteAudio
                )
            )

            if json {
                try CLIOutput.printJSON(
                    ExportReport(
                        meetingID: meeting.id,
                        notesPath: result.notesURL.path,
                        exportPath: result.exportURL.path,
                        deletedAudio: result.deletedAudio.map(\.path)
                    )
                )
                return
            }

            print("Notes:  \(result.notesURL.path)")
            print("Export: \(result.exportURL.path)")
            if !result.deletedAudio.isEmpty {
                print("Deleted audio: \(result.deletedAudio.count) file(s)")
            }
            if !noReveal {
                revealInFinder(result.exportURL)
            }
        } catch {
            CLIOutput.printError(error.localizedDescription)
            throw ExitCode.failure
        }
    }
}

struct DeleteCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Delete a meeting and its local recording."
    )

    @Argument(help: "Meeting ID or unique prefix.")
    var id: String

    @Flag(name: .long, help: "Confirm deletion.")
    var yes = false

    @Flag(name: .customLong("delete-export"), help: "Also delete the last exported Markdown file.")
    var deleteExport = false

    func run() throws {
        guard yes else {
            throw ValidationError("Refusing to delete \(id) without --yes.")
        }
        let config = AppConfig.live()
        Logging.bootstrap(paths: config.paths)
        do {
            let library = try openMeetingLibrary(config: config)
            let record = try library.find(prefix: id)
            try TranscriptionService.removeLegacyCache(appSupport: config.paths.appSupport)
            try library.delete(
                meetingID: record.id,
                recordingsDirectory: config.paths.recordings,
                deleteFiles: true,
                deleteExport: deleteExport
            )
            print("Deleted \(record.id.uuidString) — \(record.title)")
        } catch {
            CLIOutput.printError(error.localizedDescription)
            throw ExitCode.failure
        }
    }
}

struct PurgeAudioCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "purge-audio",
        abstract: "Delete expired recording audio, without removing transcripts or notes."
    )

    @Flag(help: "Also delete unprocessed, kept, and legacy audio immediately.")
    var all = false

    @Flag(help: "Confirm permanent audio deletion.")
    var yes = false

    func run() throws {
        guard yes else { throw ValidationError("Refusing to delete audio without --yes.") }
        let paths = AppConfig.live().paths
        Logging.bootstrap(paths: paths)
        let library = try MeetingLibrary(paths: paths)
        let result = try MeetingAudioPurgeService.purge(
            paths: paths, library: library, scope: all ? .all : .expired
        )
        print("Deleted \(result.deletedFiles) audio file(s). Skipped \(result.busyMeetings) busy meeting(s).")
    }
}

struct StorageCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "storage",
        abstract: "Show local storage usage."
    )

    @Flag(name: .long, help: "Print JSON.")
    var json = false

    func run() throws {
        let config = AppConfig.live()
        Logging.bootstrap(paths: config.paths)
        do {
            let library = try openMeetingLibrary(config: config)
            let report = try StorageUsage.report(
                library: library,
                recordingsDirectory: config.paths.recordings
            )
            if json {
                try CLIOutput.printJSON(report)
                return
            }

            print("Database:    \(Format.bytes(report.databaseBytes))")
            print("Recordings:  \(Format.bytes(report.recordingsBytes))")
            print("Audio:       \(Format.bytes(report.audioBytes))")
            print("Exports:     \(Format.bytes(report.exportBytes))")
            print("Meetings:    \(report.meetingCount)")
            print("")
            print("MEETING".padded(36) + "  " + "DIRECTORY".padded(12) + "  "
                + "AUDIO".padded(10) + "  TITLE")
            for meeting in report.meetings {
                let title = meeting.title.count > 44
                    ? String(meeting.title.prefix(43)) + "…"
                    : meeting.title
                print(
                    meeting.id.uuidString.padded(36) + "  "
                        + Format.bytes(meeting.directoryBytes).padded(12) + "  "
                        + Format.bytes(meeting.audioBytes).padded(10) + "  "
                        + title
                )
            }
        } catch {
            CLIOutput.printError(error.localizedDescription)
            throw ExitCode.failure
        }
    }
}

private func revealInFinder(_ url: URL) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    process.arguments = ["-R", url.path]
    try? process.run()
}
