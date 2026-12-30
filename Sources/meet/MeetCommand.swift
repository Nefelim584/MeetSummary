import ArgumentParser
import MeetingCore

@main
struct Meet: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "meet",
        abstract: "Local meeting transcription and summary.",
        discussion: "All processing stays on this Mac. See todo.md for the phase plan.",
        version: "\(AppInfo.version) (\(AppInfo.build))",
        subcommands: [
            VersionCommand.self,
            DoctorCommand.self,
            LLMCommand.self,
            RecordingsCommand.self,
            TranscribeCommand.self,
            TranscriptCommand.self,
            DiarizeCommand.self,
            RenameSpeakerCommand.self,
            ListCommand.self,
            ShowCommand.self,
            ExportCommand.self,
            DeleteCommand.self,
            PurgeAudioCommand.self,
            StorageCommand.self,
            SummarizeCommand.self,
            BackupCommand.self,
            RestoreCommand.self,
        ]
    )
}
