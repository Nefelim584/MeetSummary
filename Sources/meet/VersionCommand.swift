import ArgumentParser
import MeetingCore

struct VersionCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "version",
        abstract: "Print version information."
    )

    @Flag(name: .long, help: "Print JSON.")
    var json = false

    func run() throws {
        if json {
            try CLIOutput.printJSON(VersionInfo.current)
        } else {
            print("\(AppInfo.name) \(AppInfo.version) (build \(AppInfo.build))")
        }
    }
}
