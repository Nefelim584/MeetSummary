import ArgumentParser
import Foundation
import MeetingCore

struct RenameSpeakerCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "rename-speaker",
        abstract: "Rename a speaker without re-running diarization."
    )

    @Argument(help: "Meeting ID or unique prefix.")
    var meetingID: String

    @Argument(help: "Speaker ID, for example spk_0 or me.")
    var speakerID: String

    @Argument(help: "New display name.")
    var displayName: String

    func run() throws {
        let config = AppConfig.live()
        Logging.bootstrap(paths: config.paths)
        do {
            let library = try openMeetingLibrary(config: config)
            let record = try library.find(prefix: meetingID)
            let meeting = try MeetingMetadataStore.load(
                id: record.id,
                in: config.paths.recordings
            )
            let directory = URL(fileURLWithPath: meeting.directory, isDirectory: true)
            let registry = try SpeakerStore.rename(
                speakerID: speakerID,
                displayName: displayName,
                in: directory
            )
            let name = registry.speaker(speakerID)?.displayName ?? displayName
            try library.refresh(meeting: meeting)
            try MeetingExportService.refreshExisting(
                meeting: meeting,
                library: library
            )
            print("Renamed \(speakerID) to \(name)")
        } catch {
            CLIOutput.printError(error.localizedDescription)
            throw ExitCode.failure
        }
    }
}
