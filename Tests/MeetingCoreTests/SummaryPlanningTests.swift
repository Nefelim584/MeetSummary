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
}
