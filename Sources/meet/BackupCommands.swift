import ArgumentParser
import Foundation
import MeetingCore

struct BackupCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "backup",
        abstract: "Back up meetings and the library database without WAV audio by default."
    )

    @Option(name: .long, help: "Destination .tar.gz path. Defaults to ~/Desktop.")
    var output: String?

    @Flag(help: "Include all remaining WAV files, including unprocessed recordings.")
    var includeAudio = false

    func run() throws {
        let config = AppConfig.live()
        Logging.bootstrap(paths: config.paths)

        let destination: URL
        if let output, !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            destination = URL(
                fileURLWithPath: NSString(string: output).expandingTildeInPath
            )
        } else {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd-HHmm"
            destination = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Desktop", isDirectory: true)
                .appendingPathComponent(
                    "MeetSummary-backup-\(formatter.string(from: Date())).tar.gz"
                )
        }

        do {
            let result = try MeetingBackupService.createBackup(
                paths: config.paths,
                destination: destination,
                includeAudio: includeAudio
            )
            print("Backup written to \(result.archiveURL.path)")
            if let size = result.byteCount {
                print("Size: \(Format.bytes(size))")
            }
            print("Recordings: \(result.includedRecordings ? "yes" : "no")")
            print("WAV audio: \(includeAudio ? "included if present" : "excluded")")
            print("Database: \(result.includedDatabase ? "yes" : "no")")
        } catch {
            CLIOutput.printError(error.localizedDescription)
            throw ExitCode.failure
        }
    }
}

struct RestoreCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "restore",
        abstract: "Restore recordings and the library database from a backup archive."
    )

    @Argument(help: "Backup .tar.gz path.")
    var archive: String

    @Flag(name: .long, help: "Confirm the destructive restore.")
    var yes = false

    func run() throws {
        guard yes else {
            print("Refusing to restore without --yes. Quit MeetSummary first, then re-run.")
            throw ExitCode.failure
        }

        let config = AppConfig.live()
        Logging.bootstrap(paths: config.paths)
        let archiveURL = URL(
            fileURLWithPath: NSString(string: archive).expandingTildeInPath
        )

        do {
            let result = try MeetingBackupService.restoreBackup(
                archive: archiveURL,
                paths: config.paths
            )
            print("Restored: recordings=\(result.restoredRecordings), "
                + "database=\(result.restoredDatabase)")
            print("Quit MeetSummary before launching; existing live data was replaced.")
        } catch {
            CLIOutput.printError(error.localizedDescription)
            throw ExitCode.failure
        }
    }
}
