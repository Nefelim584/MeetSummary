import Foundation

public struct SummaryOptions: Sendable, Equatable {
    public var targetChunkTokens: Int
    public var overlapTurns: Int
    public var maxMapTokens: Int
    public var maxFinalTokens: Int
    public var temperature: Double
    public var timeout: TimeInterval
    public var maxEvidenceTokens: Int

    public init(
        targetChunkTokens: Int = 6_000,
        overlapTurns: Int = 1,
        maxMapTokens: Int = 768,
        maxFinalTokens: Int = 3_072,
        temperature: Double = 0.15,
        timeout: TimeInterval = 900,
        maxEvidenceTokens: Int = 7_000
    ) {
        self.targetChunkTokens = targetChunkTokens
        self.overlapTurns = overlapTurns
        self.maxMapTokens = maxMapTokens
        self.maxFinalTokens = maxFinalTokens
        self.temperature = temperature
        self.timeout = timeout
        self.maxEvidenceTokens = maxEvidenceTokens
    }

    /// Scales chunk, evidence, and completion token budgets from the configured
    /// LLM context window so reduced context sizes never guarantee overflow.
    /// At the default 16,384 context size this matches the tuned default budgets.
    public static func forContextSize(
        _ contextSize: Int,
        overlapTurns: Int = 1,
        temperature: Double = 0.15,
        timeout: TimeInterval = 900
    ) -> SummaryOptions {
        let ctx = max(2_048, contextSize)
        let maxFinalTokens = min(3_072, max(512, (ctx * 3) / 16))
        let maxMapTokens = min(768, max(256, ctx / 16))
        let promptOverhead = min(512, ctx / 5)
        let maxInputBudget = max(512, (ctx * 4) / 5 - maxFinalTokens - promptOverhead)

        let scaledEvidence = (ctx * 7_000) / 16_384
        let maxEvidenceTokens = min(maxInputBudget, max(512, scaledEvidence))

        let scaledChunk = (ctx * 6_000) / 16_384
        let targetChunkTokens = min(maxEvidenceTokens, max(512, scaledChunk))

        return SummaryOptions(
            targetChunkTokens: targetChunkTokens,
            overlapTurns: overlapTurns,
            maxMapTokens: maxMapTokens,
            maxFinalTokens: maxFinalTokens,
            temperature: temperature,
            timeout: timeout,
            maxEvidenceTokens: maxEvidenceTokens
        )
    }
}

public enum SummaryServiceError: Error, LocalizedError, Sendable {
    case emptyTranscript
    case noChunks
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .emptyTranscript:
            return "the meeting has no transcript text to summarize"
        case .noChunks:
            return "could not build summary chunks"
        case .invalidResponse(let message):
            return "the model did not produce a valid summary: \(message)"
        }
    }
}

public struct SummaryRunResult: Sendable {
    public var summary: MeetingSummary
    public var plan: SummaryPlan
    public var usage: SummaryUsage

    public init(summary: MeetingSummary, plan: SummaryPlan, usage: SummaryUsage) {
        self.summary = summary
        self.plan = plan
        self.usage = usage
    }
}

public struct SummaryService: Sendable {
    public let client: LLMClient

    public init(client: LLMClient) {
        self.client = client
    }

    public func plan(
        meeting: MeetingMetadata,
        transcript: Transcript,
        speakers: SpeakerRegistry?,
        options: SummaryOptions? = nil
    ) -> SummaryPlan {
        let resolved = options ?? SummaryOptions.forContextSize(client.config.contextSize)
        return SummaryTranscript.plan(
            transcript: transcript,
            speakers: speakers,
            targetChunkTokens: resolved.targetChunkTokens,
            overlapTurns: resolved.overlapTurns
        )
    }

    public func summarize(
        meeting: MeetingMetadata,
        transcript: Transcript,
        speakers: SpeakerRegistry?,
        options: SummaryOptions? = nil,
        progress: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> SummaryRunResult {
        try Task.checkCancellation()
        let resolved = options ?? SummaryOptions.forContextSize(client.config.contextSize)
        let plan = plan(
            meeting: meeting,
            transcript: transcript,
            speakers: speakers,
            options: resolved
        )
        guard !plan.turns.isEmpty else {
            throw SummaryServiceError.emptyTranscript
        }
        guard !plan.chunks.isEmpty else {
            throw SummaryServiceError.noChunks
        }

        let started = Date()
        var usage = SummaryUsage()
        var mapNotes: [String] = []
        let singleChunk = plan.chunks.count == 1 ? plan.chunks[0] : nil

        if plan.chunks.count > 1 {
            for chunk in plan.chunks {
                try Task.checkCancellation()
                progress("Summarizing part \(chunk.index + 1)/\(plan.chunks.count)…")
                let result = try await client.chat(
                    messages: [
                        SummaryPromptBuilder.systemMessage(),
                        SummaryPromptBuilder.mapPrompt(
                            chunk: chunk,
                            totalChunks: plan.chunks.count
                        ),
                    ],
                    maxTokens: resolved.maxMapTokens,
                    temperature: resolved.temperature,
                    timeout: resolved.timeout
                )
                usage.requests += 1
                usage.completionTokens += result.completionTokens ?? 0
                mapNotes.append(result.text)
            }
        }

        let participants = plan.turns.map(\.speaker).reduce(into: [String]()) { result, name in
            if !result.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                result.append(name)
            }
        }

        var validationErrors: [String] = []
        var validationWarnings: [String] = []
        var finalSummary: MeetingSummary?
        var fallbackText: String?
        var fallbackErrors: [String] = []

        for attempt in 0..<2 {
            try Task.checkCancellation()
            progress(attempt == 0 ? "Writing final notes…" : "Repairing invalid summary JSON…")
            let evidence = capEvidence(mapNotes, tokens: resolved.maxEvidenceTokens)
            let prompt = SummaryPromptBuilder.finalPrompt(
                meeting: meeting,
                participants: participants,
                mapNotes: evidence,
                singleChunk: singleChunk,
                validationErrors: validationErrors
            )
            // Propagate transport, HTTP, timeout, and cancellation errors directly;
            // fallback is reserved for unparseable/unrepairable model JSON only.
            let result = try await client.chat(
                messages: [SummaryPromptBuilder.systemMessage(), prompt],
                maxTokens: resolved.maxFinalTokens,
                temperature: resolved.temperature,
                timeout: resolved.timeout
            )
            usage.requests += 1
            usage.completionTokens += result.completionTokens ?? 0

            do {
                let decoded = try SummaryJSON.decode(result.text)
                let candidate = MeetingSummary(
                    meetingID: meeting.id,
                    meetingTitle: meeting.title,
                    generatedAt: Date(),
                    model: client.config.modelPath.lastPathComponent,
                    promptVersion: SummaryPromptBuilder.version,
                    summary: decoded.summary,
                    decisions: decoded.decisions,
                    actionItems: decoded.actionItems,
                    openQuestions: decoded.openQuestions,
                    warnings: [],
                    usage: nil,
                    wallTimeSeconds: nil,
                    chunkCount: plan.chunks.count,
                    fallback: false
                )
                let validation = SummaryValidator.validate(
                    candidate,
                    transcript: transcript,
                    participants: participants
                )
                validationWarnings = validation.warnings
                if validation.errors.isEmpty {
                    finalSummary = candidate
                    break
                }
                validationErrors = validation.errors
                fallbackText = result.text
                if attempt == 1 {
                    fallbackErrors = validation.errors
                }
            } catch {
                validationErrors = [error.localizedDescription]
                fallbackText = result.text
                if attempt == 1 {
                    fallbackErrors = validationErrors
                }
            }
        }

        let elapsed = Date().timeIntervalSince(started)
        usage.totalElapsedSeconds = elapsed

        let summary: MeetingSummary
        if var finalSummary {
            finalSummary.warnings = validationWarnings
            finalSummary.usage = usage
            finalSummary.wallTimeSeconds = elapsed
            summary = finalSummary
        } else {
            let raw = fallbackText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            summary = MeetingSummary(
                meetingID: meeting.id,
                meetingTitle: meeting.title,
                generatedAt: Date(),
                model: client.config.modelPath.lastPathComponent,
                promptVersion: SummaryPromptBuilder.version,
                summary: raw,
                warnings: validationWarnings + fallbackErrors,
                usage: usage,
                wallTimeSeconds: elapsed,
                chunkCount: plan.chunks.count,
                fallback: true
            )
        }

        return SummaryRunResult(summary: summary, plan: plan, usage: usage)
    }

    private func capEvidence(_ notes: [String], tokens: Int) -> [String] {
        guard !notes.isEmpty else { return [] }
        let limit = max(1, tokens)
        var result: [String] = []
        var used = 0
        for note in notes {
            if used >= limit { break }
            let noteTokens = SummaryTranscript.estimateTokens(note)
            if used + noteTokens <= limit {
                result.append(note)
                used += noteTokens
            } else {
                let remaining = limit - used
                let truncated = SummaryTranscript.prefix(note, maxTokens: remaining)
                if !truncated.isEmpty {
                    result.append(truncated + "…")
                }
                used = limit
            }
        }
        return result
    }
}
