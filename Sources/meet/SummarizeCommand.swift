import ArgumentParser
import Foundation
import MeetingCore

struct SummaryDryRunReport: Codable {
    var meetingID: UUID
    var chunks: Int
    var turns: Int
    var estimatedTokens: Int
    var mapReduce: Bool
    var promptVersion: String
    var contextSize: Int
    var targetChunkTokens: Int
}

struct SummarizeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "summarize",
        abstract: "Generate structured notes locally or with an explicitly selected LLM."
    )

    @Argument(help: "Meeting ID or unique prefix.")
    var meetingID: String

    @Flag(name: .long, help: "Regenerate an existing summary.")
    var force = false

    @Flag(name: .customLong("dry-run"), help: "Print chunking and token estimates without calling the LLM.")
    var dryRun = false

    @OptionGroup var provider: LLMArguments

    @Flag(name: .customLong("start-llm"), help: "Start a temporary llm server if one is not running.")
    var startLLM = false

    @Flag(name: .long, help: "Print the summary JSON.")
    var json = false

    func run() async throws {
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
            let transcript = try TranscriptStore.load(from: directory)
            let speakers = SpeakerStore.loadIfPresent(from: directory)

            let llmConfig = try provider.resolve(base: config.llm, completion: true)
            let summaryOptions = SummaryOptions.forContextSize(llmConfig.contextSize)
            let service = SummaryService(client: LLMClient(config: llmConfig))
            let plan = service.plan(
                meeting: meeting,
                transcript: transcript,
                speakers: speakers,
                options: summaryOptions
            )

            if dryRun {
                let report = SummaryDryRunReport(
                    meetingID: meeting.id,
                    chunks: plan.chunks.count,
                    turns: plan.turns.count,
                    estimatedTokens: plan.estimatedTokens,
                    mapReduce: plan.isMapReduce,
                    promptVersion: SummaryPromptBuilder.version,
                    contextSize: llmConfig.contextSize,
                    targetChunkTokens: summaryOptions.targetChunkTokens
                )
                if json {
                    try CLIOutput.printJSON(report)
                } else {
                    print("Meeting:       \(meeting.title)")
                    print("Context:       \(report.contextSize) tokens (chunk budget ~\(report.targetChunkTokens))")
                    print("Chunks:        \(report.chunks)")
                    print("Turns:         \(report.turns)")
                    print("Transcript:    ~\(report.estimatedTokens) tokens")
                    print("Mode:          \(report.mapReduce ? "map-reduce" : "single-pass")")
                    print("Prompt:        \(report.promptVersion)")
                }
                return
            }

            if !force, let existing = SummaryStore.loadIfPresent(from: directory) {
                if json {
                    try CLIOutput.printJSON(existing)
                } else {
                    print("Summary already exists (\(existing.generatedAt.formatted())). Use --force to regenerate.")
                    print("Model: \(existing.model)")
                }
                return
            }

            let progress: @Sendable (String) -> Void = { message in
                CLIOutput.printProgress(message)
            }
            let sessionManager = LLMSessionManager()
            let result = try await sessionManager.withSummarySession(
                config: llmConfig,
                logsDirectory: config.paths.logs,
                autoStart: startLLM,
                onStarting: { CLIOutput.printProgress("starting local llm server…") }
            ) {
                return try await service.summarize(
                    meeting: meeting,
                    transcript: transcript,
                    speakers: speakers,
                    options: summaryOptions,
                    progress: progress
                )
            }
            try SummaryStore.write(result.summary, to: directory)
            try MeetingExportService.writeNotes(meeting: meeting, library: library)

            if json {
                try CLIOutput.printJSON(result.summary)
                return
            }

            print("Meeting:  \(meeting.title)")
            print("Model:    \(result.summary.model)")
            print("Prompt:   \(result.summary.promptVersion)")
            print("Chunks:   \(result.summary.chunkCount) (\(result.plan.isMapReduce ? "map-reduce" : "single-pass"))")
            print("Requests: \(result.usage.requests)")
            print("Tokens:   \(result.usage.completionTokens) completion")
            print("Time:     \(Format.seconds(result.summary.wallTimeSeconds ?? 0))")
            print("")
            if result.summary.fallback {
                print("WARNING: structured JSON failed; raw fallback saved.")
            }
            print("Summary:")
            print(result.summary.summary)
            if !result.summary.decisions.isEmpty {
                print("")
                print("Decisions:")
                for decision in result.summary.decisions {
                    print("  - \(decision)")
                }
            }
            if !result.summary.actionItems.isEmpty {
                print("")
                print("Action items:")
                for item in result.summary.actionItems {
                    var line = "  - \(item.text)"
                    if let timestamp = item.timestamp { line += " [\(timestamp)]" }
                    if let owner = item.owner { line += " owner: \(owner)" }
                    print(line)
                }
            }
            if !result.summary.openQuestions.isEmpty {
                print("")
                print("Open questions:")
                for question in result.summary.openQuestions {
                    print("  - \(question)")
                }
            }
            if !result.summary.warnings.isEmpty {
                print("")
                print("Warnings:")
                for warning in result.summary.warnings {
                    print("  ! \(warning)")
                }
            }
            print("")
            print("Notes: \(directory.appendingPathComponent("notes.md").path)")
        } catch {
            CLIOutput.printError(error.localizedDescription)
            throw ExitCode.failure
        }
    }
}
