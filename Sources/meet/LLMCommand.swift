import ArgumentParser
import Foundation
import MeetingCore

struct LLMCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "llm",
        abstract: "Inspect the local llm server.",
        subcommands: [LLMCheckCommand.self]
    )
}

struct LLMCheckCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "check",
        abstract: "Check the llm server and optionally send one prompt."
    )

    @Flag(
        name: .long,
        help: "Start a temporary llm server if none is running; stop it afterwards."
    )
    var start = false

    @Option(name: .long, help: "Prompt to send after the health check.")
    var prompt: String?

    @Flag(name: .long, help: "Print JSON.")
    var json = false

    func run() async throws {
        let config = AppConfig.live()
        Logging.bootstrap(paths: config.paths)

        let client = LLMClient(config: config.llm)
        let sessionManager = LLMSessionManager()
        let report: LLMCheckReport
        do {
            report = try await sessionManager.withSession(
                config: config.llm,
                logsDirectory: config.paths.logs,
                autoStart: start,
                startupTimeout: 120
            ) { session in
                guard case .up(let models) = session.health else {
                    let reason = session.health.reason ?? "not reachable"
                    let message = "LLM server is not reachable at "
                        + "\(config.llm.modelsURL.absoluteString): \(reason)"
                    return LLMCheckReport(
                        url: config.llm.modelsURL.absoluteString,
                        running: false,
                        models: [],
                        startedByCLI: session.startedTemporarily,
                        response: nil,
                        elapsedSeconds: nil,
                        completionTokens: nil,
                        tokensPerSecond: nil,
                        error: message
                    )
                }

                var chatResult: LLMChatResult?
                var chatError: String?
                if let prompt {
                    do {
                        chatResult = try await client.chat(prompt: prompt)
                    } catch {
                        chatError = error.localizedDescription
                    }
                }
                return LLMCheckReport(
                    url: config.llm.modelsURL.absoluteString,
                    running: true,
                    models: models,
                    startedByCLI: session.startedTemporarily,
                    response: chatResult?.text,
                    elapsedSeconds: chatResult?.elapsedSeconds,
                    completionTokens: chatResult?.completionTokens,
                    tokensPerSecond: chatResult?.tokensPerSecond,
                    error: chatError
                )
            }
        } catch {
            let message = "Could not start llm: \(error.localizedDescription)"
            try emit(
                LLMCheckReport(
                    url: config.llm.modelsURL.absoluteString,
                    running: false,
                    models: [],
                    startedByCLI: false,
                    response: nil,
                    elapsedSeconds: nil,
                    completionTokens: nil,
                    tokensPerSecond: nil,
                    error: message
                )
            )
            throw ExitCode.failure
        }

        try emit(report)
        if !report.running {
            if !json {
                print("Start it in another terminal:")
                print("  \(config.llm.launchCommand)")
            }
            throw ExitCode.failure
        }
        if let elapsed = report.elapsedSeconds {
            Log.info(
                .llm,
                "llm check prompt completed in \(String(format: "%.2f", elapsed))s"
            )
        }
        if report.error != nil {
            throw ExitCode.failure
        }
    }

    private func emit(_ report: LLMCheckReport) throws {
        if json {
            try CLIOutput.printJSON(report)
            return
        }

        print("LLM server: \(report.url)")
        print("Status: running\(report.startedByCLI ? " (temporary; stopping after this command)" : "")")
        print("Models: \(report.models.isEmpty ? "none reported" : report.models.joined(separator: ", "))")
        if let response = report.response {
            let tokens = report.completionTokens.map(String.init) ?? "?"
            let speed = report.tokensPerSecond.map { String(format: "%.1f", $0) } ?? "?"
            let elapsed = report.elapsedSeconds.map { String(format: "%.2f", $0) } ?? "?"
            print("Response (\(elapsed)s, \(tokens) completion tokens, \(speed) tok/s):")
            print(response)
        }
        if let error = report.error {
            CLIOutput.printError("Prompt failed: \(error)")
        }
    }
}
