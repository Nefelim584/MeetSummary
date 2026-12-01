import ArgumentParser
import Foundation
import MeetingCore

struct RecordingsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "recordings",
        abstract: "Inspect local recordings.",
        subcommands: [
            RecordingsListCommand.self,
            RecordingsShowCommand.self,
        ]
    )
}

struct RecordingsListCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List local meetings."
    )

    @Flag(name: .long, help: "Print JSON.")
    var json = false

    func run() throws {
        let config = AppConfig.live()
        Logging.bootstrap(paths: config.paths)
        Log.info(.cli, "recordings list")

        let meetings = MeetingMetadataStore.list(in: config.paths.recordings)
        if json {
            try CLIOutput.printJSON(meetings)
            return
        }

        guard !meetings.isEmpty else {
            print("No meetings in \(config.paths.recordings.path)")
            return
        }

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm"

        print("ID".padded(36) + "  " + "CREATED".padded(16) + "  " + "DURATION".padded(8)
            + "  " + "STATUS".padded(10) + "  TITLE")
        for meeting in meetings {
            let title = meeting.title.count > 48
                ? String(meeting.title.prefix(47)) + "…"
                : meeting.title
            print(
                meeting.id.uuidString.padded(36) + "  "
                    + dateFormatter.string(from: meeting.createdAt).padded(16) + "  "
                    + durationString(meeting.durationSeconds).padded(8) + "  "
                    + meeting.status.rawValue.padded(10) + "  "
                    + title
            )
        }
    }
}

struct RecordingsShowCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "show",
        abstract: "Show one meeting."
    )

    @Argument(help: "Meeting ID or unique prefix.")
    var id: String

    @Flag(name: .long, help: "Print JSON.")
    var json = false

    func run() throws {
        let config = AppConfig.live()
        Logging.bootstrap(paths: config.paths)
        Log.info(.cli, "recordings show")

        let meeting = try MeetingMetadataStore.find(
            prefix: id,
            in: config.paths.recordings
        )
        if json {
            try CLIOutput.printJSON(meeting)
            return
        }

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss"

        print("Title:     \(meeting.title)")
        print("ID:        \(meeting.id.uuidString)")
        print("Created:   \(dateFormatter.string(from: meeting.createdAt))")
        print("Updated:   \(dateFormatter.string(from: meeting.updatedAt))")
        print("Status:    \(meeting.status.rawValue)")
        print("Duration:  \(durationString(meeting.durationSeconds))")
        print("Directory: \(meeting.directory)")
        if let error = meeting.error {
            print("Error:     \(error)")
        }
        print("Tracks:")
        for track in meeting.tracks {
            let size = fileSize(
                URL(fileURLWithPath: meeting.directory)
                    .appendingPathComponent(track.fileName)
            )
            print(
                "  \(track.kind.displayName) (\(track.fileName)): "
                    + "\(Int(track.sampleRate)) Hz, \(track.channelCount) ch, "
                    + "\(durationString(track.durationSeconds)), "
                    + String(format: "offset +%.3f s", track.startOffsetSeconds)
                    + ", \(size)"
            )
        }
    }
}

private func durationString(_ seconds: Double) -> String {
    let total = max(0, Int(seconds.rounded()))
    return String(format: "%02d:%02d", total / 60, total % 60)
}

private func fileSize(_ url: URL) -> String {
    guard
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
        let size = (attributes[.size] as? NSNumber)?.int64Value
    else {
        return "missing"
    }
    return Format.bytes(size)
}

private extension String {
    func padded(_ length: Int) -> String {
        if count >= length {
            return self
        }
        return self + String(repeating: " ", count: length - count)
    }
}
