import Foundation
@testable import MeetingCore
import Testing

@Suite("Summary planning")
struct SummaryPlanningTests {
    @Test func estimatesTokensAndTruncatesTurns() {
        #expect(SummaryTranscript.estimateTokens("abcd") == 1)
        #expect(SummaryTranscript.estimateTokens("abcde") == 2)

        let fixture = SummaryFixture(turnTexts: [String(repeating: "x", count: 3_000)])
        let turns = SummaryTranscript.turns(
            transcript: fixture.transcript,
            speakers: fixture.registry
        )
        #expect(turns.count == 1)
        #expect(turns[0].speaker == "Alice")
        #expect(turns[0].text.count == SummaryTranscript.maxTurnCharacters + 1)
        #expect(turns[0].text.hasSuffix("…"))
    }

    @Test func chunksOverlapByOneTurn() {
        let texts = (0..<10).map { "Turn \($0) " + String(repeating: "a", count: 200) }
        let fixture = SummaryFixture(turnTexts: texts)
        let plan = SummaryTranscript.plan(
            transcript: fixture.transcript,
            speakers: fixture.registry,
            targetChunkTokens: 512,
            overlapTurns: 1
        )

        #expect(plan.chunks.count > 1)
        #expect(plan.estimatedTokens > 0)
        for index in 1..<plan.chunks.count {
            #expect(plan.chunks[index].turns.first == plan.chunks[index - 1].turns.last)
        }
    }

    @Test func promptContainsMetadataSchemaAndRepairErrors() {
        let fixture = SummaryFixture(turnTexts: ["Hello team."])
        let chunk = SummaryTranscript.plan(
            transcript: fixture.transcript,
            speakers: fixture.registry
        ).chunks[0]
        let map = SummaryPromptBuilder.mapPrompt(chunk: chunk, totalChunks: 2)
        #expect(map.content.contains("part 1 of 2"))
        #expect(map.content.contains("Hello team."))

        let final = SummaryPromptBuilder.finalPrompt(
            meeting: fixture.meeting,
            participants: ["Alice"],
            mapNotes: ["evidence"],
            singleChunk: nil,
            validationErrors: ["timestamp missing"]
        )
        #expect(final.content.contains("Summary test"))
        #expect(final.content.contains("\"action_items\""))
        #expect(final.content.contains("timestamp missing"))
        #expect(final.content.contains("EVIDENCE NOTES"))
    }

    @Test func summaryStoreRoundTrips() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummarySummaryStore-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = SummaryFixture(turnTexts: ["Hello team."])
        let summary = MeetingSummary(
            meetingID: fixture.meeting.id,
            meetingTitle: fixture.meeting.title,
            generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            model: "model",
            promptVersion: "v1",
            summary: "Text",
            decisions: ["D"],
            actionItems: [SummaryActionItem(text: "A", timestamp: "00:00:00")],
            openQuestions: ["Q"],
            warnings: ["W"],
            usage: SummaryUsage(requests: 2, completionTokens: 10, totalElapsedSeconds: 3),
            wallTimeSeconds: 3,
            chunkCount: 1
        )
        try SummaryStore.write(summary, to: directory)
        #expect(try SummaryStore.load(from: directory) == summary)
    }

    @Test func estimatesTokensForCyrillicAndNonASCII() {
        #expect(SummaryTranscript.estimateTokens("") == 0)
        // ASCII: ~4 chars per token
        #expect(SummaryTranscript.estimateTokens(String(repeating: "a", count: 400)) == 100)
        // Cyrillic (2 UTF-8 bytes per char): ~2 chars per token (2x ASCII density)
        #expect(SummaryTranscript.estimateTokens(String(repeating: "а", count: 400)) == 200)
        // CJK (3 UTF-8 bytes per char): ~1.33 chars per token
        #expect(SummaryTranscript.estimateTokens(String(repeating: "漢", count: 400)) == 300)

        // Prefix truncation respects UTF-8 token budget without splitting graphemes
        let russian = String(repeating: "Привет ", count: 50)
        let truncated = SummaryTranscript.prefix(russian, maxTokens: 20)
        #expect(SummaryTranscript.estimateTokens(truncated) <= 20)
        #expect(!truncated.isEmpty)
        #expect(russian.hasPrefix(truncated))
    }

    @Test func summaryOptionsScaleWithContextSize() {
        let atDefault = SummaryOptions.forContextSize(16_384)
        #expect(atDefault == SummaryOptions())

        for ctx in [2_048, 4_096, 8_192, 16_384, 32_768] {
            let options = SummaryOptions.forContextSize(ctx)
            #expect(options.targetChunkTokens <= options.maxEvidenceTokens)
            // Input + final output + prompt overhead must leave headroom inside ctx.
            #expect(options.maxEvidenceTokens + options.maxFinalTokens < ctx)
            #expect(options.targetChunkTokens + options.maxMapTokens < ctx)
        }

        let small = SummaryOptions.forContextSize(4_096)
        #expect(small.targetChunkTokens < atDefault.targetChunkTokens)
        #expect(small.maxEvidenceTokens < atDefault.maxEvidenceTokens)
        #expect(small.maxFinalTokens < atDefault.maxFinalTokens)
    }

    @Test func promptTemplatesMatchPromptFiles() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let promptsDir = repoRoot.appendingPathComponent("Prompts", isDirectory: true)

        func loadPrompt(_ name: String) throws -> String {
            let url = promptsDir.appendingPathComponent(name)
            return try String(contentsOf: url, encoding: .utf8)
                .trimmingCharacters(in: .newlines)
        }

        #expect(try loadPrompt("summary-system.txt") == SummaryPromptBuilder.systemTemplate)
        #expect(try loadPrompt("summary-map.txt") == SummaryPromptBuilder.mapTemplate)
        #expect(try loadPrompt("summary-final.txt") == SummaryPromptBuilder.finalTemplate)
    }
}
