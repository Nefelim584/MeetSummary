import Foundation
@testable import MeetingCore
import Testing

@Suite("Summary validation and JSON")
struct SummaryValidationTests {
    @Test func parsesFencedAndProseWrappedJSON() throws {
        let raw = "Here is the result:\n```json\n\(validSummaryJSON())\n```\nDone."
        let decoded = try SummaryJSON.decode(raw)
        #expect(decoded.summary.contains("Alice"))
        #expect(decoded.decisions == ["Proceed with the two-stage rollout."])
        #expect(decoded.actionItems.count == 1)
        #expect(decoded.actionItems[0].owner == "Alice")
        #expect(decoded.openQuestions.count == 1)
    }

    @Test func acceptsActionItemAsString() throws {
        let raw = """
        {"summary":"S","decisions":[],"action_items":["Do the thing"],"open_questions":[]}
        """
        let decoded = try SummaryJSON.decode(raw)
        #expect(decoded.actionItems.first?.text == "Do the thing")
    }

    @Test func rejectsMissingOrEmptyRequiredFields() {
        do {
            _ = try SummaryJSON.decode(#"{"summary":"","decisions":[],"action_items":[],"open_questions":[]}"#)
            Issue.record("expected empty summary error")
        } catch {
            // expected
        }
        do {
            _ = try SummaryJSON.decode(#"{"summary":"S","decisions":[]}"#)
            Issue.record("expected decoding error")
        } catch {
            // expected
        }
    }

    @Test func validatesTimestampsOwnersAndDueDates() throws {
        let fixture = SummaryFixture(turnTexts: ["First turn.", "Second turn."])
        let decoded = try SummaryJSON.decode(validSummaryJSON(timestamp: "00:00:00"))
        let valid = MeetingSummary(
            meetingID: fixture.meeting.id,
            meetingTitle: fixture.meeting.title,
            generatedAt: Date(),
            model: "m",
            promptVersion: "v",
            summary: decoded.summary,
            decisions: decoded.decisions,
            actionItems: decoded.actionItems,
            openQuestions: decoded.openQuestions
        )
        let ok = SummaryValidator.validate(
            valid,
            transcript: fixture.transcript,
            participants: ["Alice"]
        )
        #expect(ok.errors.isEmpty)
        #expect(ok.warnings.isEmpty)

        var missing = valid
        missing.actionItems[0].timestamp = nil
        let missingResult = SummaryValidator.validate(
            missing,
            transcript: fixture.transcript,
            participants: ["Alice"]
        )
        #expect(!missingResult.errors.isEmpty)

        var ungrounded = valid
        ungrounded.actionItems[0].timestamp = "00:00:20"
        ungrounded.actionItems[0].owner = "Bob"
        ungrounded.actionItems[0].due = "Friday"
        let warnings = SummaryValidator.validate(
            ungrounded,
            transcript: fixture.transcript,
            participants: ["Alice"]
        )
        #expect(warnings.errors.isEmpty)
        #expect(warnings.warnings.count >= 3)
    }

    @Test func rendersSummarySectionsInMarkdown() throws {
        let fixture = SummaryFixture(turnTexts: ["Hello team."])
        let summary = MeetingSummary(
            meetingID: fixture.meeting.id,
            meetingTitle: fixture.meeting.title,
            generatedAt: Date(),
            model: "m",
            promptVersion: "v",
            summary: "The team agreed.",
            decisions: ["Ship it."],
            actionItems: [
                SummaryActionItem(
                    text: "Alice prepares the checklist.",
                    owner: "Alice",
                    due: "Friday",
                    timestamp: "00:00:00"
                ),
            ],
            openQuestions: ["What about the pilot?"]
        )
        let markdown = MeetingMarkdown.render(
            meeting: fixture.meeting,
            transcript: fixture.transcript,
            speakers: fixture.registry,
            generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            summary: summary
        )
        #expect(markdown.contains("The team agreed."))
        #expect(markdown.contains("- Ship it."))
        #expect(markdown.contains("Alice prepares the checklist."))
        #expect(markdown.contains("timestamp 00:00:00"))
        #expect(markdown.contains("What about the pilot?"))
        #expect(!markdown.contains("_Not generated yet._"))
    }
}
