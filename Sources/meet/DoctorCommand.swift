import ArgumentParser
import Foundation
import MeetingCore

struct DoctorCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Check local prerequisites."
    )

    @Flag(
        name: .customLong("start-llm"),
        help: "Start a temporary llm server if one is not running, then stop it."
    )
    var startLLM = false

    @Flag(name: .long, help: "Print JSON.")
    var json = false

    func run() async throws {
        let config = AppConfig.live()
        Logging.bootstrap(paths: config.paths)
        Log.info(.cli, "doctor started")

        let report = await Doctor(context: .live(appConfig: config))
            .run(startLLMServer: startLLM)

        if json {
            try CLIOutput.printJSON(report)
        } else {
            print(report.humanReadable())
        }
        Log.info(
            .doctor,
            "doctor completed: \(report.summary.passed) passed, "
                + "\(report.summary.warnings) warnings, \(report.summary.failed) failed"
        )
        if !report.healthy {
            throw ExitCode.failure
        }
    }
}
