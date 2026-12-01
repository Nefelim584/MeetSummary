import ArgumentParser
import Foundation
import MeetingCore

struct VersionCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "version",
        abstract: "Print version information."
    )

    @Flag(name: .long, help: "Print JSON.")
    var json = false

    func run() throws {
        let info = VersionInfo(
            name: AppInfo.name,
            version: AppInfo.version,
            build: AppInfo.build,
            bundleIdentifier: AppInfo.bundleIdentifier,
            minimumSystemVersion: AppInfo.minimumMacOS.description
        )
        if json {
            try CLIOutput.printJSON(info)
        } else {
            print("\(AppInfo.name) \(AppInfo.version) (build \(AppInfo.build))")
        }
    }
}

private struct VersionInfo: Codable {
    let name: String
    let version: String
    let build: String
    let bundleIdentifier: String
    let minimumSystemVersion: String
}
