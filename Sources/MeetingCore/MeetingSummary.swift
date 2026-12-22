import Foundation

public struct SummaryActionItem: Codable, Sendable, Equatable {
    public var text: String
    public var owner: String?
    public var due: String?
    public var timestamp: String?

    public init(
        text: String,
        owner: String? = nil,
        due: String? = nil,
        timestamp: String? = nil
    ) {
        self.text = text
        self.owner = owner
        self.due = due
        self.timestamp = timestamp
    }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let text = try? single.decode(String.self) {
            self.init(text: text)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            text: try container.decode(String.self, forKey: .text),
            owner: try container.decodeIfPresent(String.self, forKey: .owner),
            due: try container.decodeIfPresent(String.self, forKey: .due),
            timestamp: try container.decodeIfPresent(String.self, forKey: .timestamp)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(text, forKey: .text)
        try container.encodeIfPresent(owner, forKey: .owner)
        try container.encodeIfPresent(due, forKey: .due)
        try container.encodeIfPresent(timestamp, forKey: .timestamp)
    }

    private enum CodingKeys: String, CodingKey {
        case text
        case owner
        case due
        case timestamp
    }
}

public struct SummaryUsage: Codable, Sendable, Equatable {
    public var requests: Int
    public var completionTokens: Int
    public var totalElapsedSeconds: Double

    public init(requests: Int = 0, completionTokens: Int = 0, totalElapsedSeconds: Double = 0) {
        self.requests = requests
        self.completionTokens = completionTokens
        self.totalElapsedSeconds = totalElapsedSeconds
    }
}

public struct MeetingSummary: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var meetingID: UUID
    public var meetingTitle: String
    public var generatedAt: Date
    public var model: String
    public var promptVersion: String
    public var summary: String
    public var decisions: [String]
    public var actionItems: [SummaryActionItem]
    public var openQuestions: [String]
    public var warnings: [String]
    public var usage: SummaryUsage?
    public var wallTimeSeconds: Double?
    public var chunkCount: Int
    public var fallback: Bool

    public init(
        schemaVersion: Int = MeetingSummary.currentSchemaVersion,
        meetingID: UUID,
        meetingTitle: String,
        generatedAt: Date,
        model: String,
        promptVersion: String,
        summary: String,
        decisions: [String] = [],
        actionItems: [SummaryActionItem] = [],
        openQuestions: [String] = [],
        warnings: [String] = [],
        usage: SummaryUsage? = nil,
        wallTimeSeconds: Double? = nil,
        chunkCount: Int = 0,
        fallback: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.meetingID = meetingID
        self.meetingTitle = meetingTitle
        self.generatedAt = generatedAt
        self.model = model
        self.promptVersion = promptVersion
        self.summary = summary
        self.decisions = decisions
        self.actionItems = actionItems
        self.openQuestions = openQuestions
        self.warnings = warnings
        self.usage = usage
        self.wallTimeSeconds = wallTimeSeconds
        self.chunkCount = chunkCount
        self.fallback = fallback
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case meetingID = "meeting_id"
        case meetingTitle = "meeting_title"
        case generatedAt = "generated_at"
        case model
        case promptVersion = "prompt_version"
        case summary
        case decisions
        case actionItems = "action_items"
        case openQuestions = "open_questions"
        case warnings
        case usage
        case wallTimeSeconds = "wall_time_seconds"
        case chunkCount = "chunk_count"
        case fallback
    }
}

public enum SummaryStoreError: Error, LocalizedError, Sendable {
    case readFailed(String)
    case writeFailed(String)
    case invalidSchema(Int)

    public var errorDescription: String? {
        switch self {
        case .readFailed(let message):
            return "could not read summary.json: \(message)"
        case .writeFailed(let message):
            return "could not write summary.json: \(message)"
        case .invalidSchema(let version):
            return "unsupported summary.json schema version \(version)"
        }
    }
}

public enum SummaryStore {
    public static let fileName = "summary.json"

    public static func encode(_ summary: MeetingSummary) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            return try encoder.encode(summary)
        } catch {
            throw SummaryStoreError.writeFailed(error.localizedDescription)
        }
    }

    public static func write(_ summary: MeetingSummary, to directory: URL) throws {
        guard summary.schemaVersion == MeetingSummary.currentSchemaVersion else {
            throw SummaryStoreError.invalidSchema(summary.schemaVersion)
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try encode(summary).write(
                to: directory.appendingPathComponent(fileName, isDirectory: false),
                options: .atomic
            )
        } catch let error as SummaryStoreError {
            throw error
        } catch {
            throw SummaryStoreError.writeFailed(error.localizedDescription)
        }
    }

    public static func load(from directory: URL) throws -> MeetingSummary {
        do {
            let data = try Data(contentsOf: directory.appendingPathComponent(fileName))
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let summary = try decoder.decode(MeetingSummary.self, from: data)
            guard summary.schemaVersion == MeetingSummary.currentSchemaVersion else {
                throw SummaryStoreError.invalidSchema(summary.schemaVersion)
            }
            return summary
        } catch let error as SummaryStoreError {
            throw error
        } catch {
            throw SummaryStoreError.readFailed(error.localizedDescription)
        }
    }

    public static func loadIfPresent(from directory: URL) -> MeetingSummary? {
        try? load(from: directory)
    }
}

public struct SummaryTurn: Sendable, Equatable {
    public var speaker: String
    public var startTime: TimeInterval
    public var endTime: TimeInterval
    public var text: String

    public init(speaker: String, startTime: TimeInterval, endTime: TimeInterval, text: String) {
        self.speaker = speaker
        self.startTime = startTime
        self.endTime = endTime
        self.text = text
    }

    public var line: String {
        "[\(SummaryTranscript.timestamp(startTime))] \(speaker): \(text)"
    }
}

public struct SummaryChunk: Sendable, Equatable {
    public var index: Int
    public var turns: [SummaryTurn]
    public var text: String
    public var estimatedTokens: Int

    public init(index: Int, turns: [SummaryTurn], text: String, estimatedTokens: Int) {
        self.index = index
        self.turns = turns
        self.text = text
        self.estimatedTokens = estimatedTokens
    }
}

public struct SummaryPlan: Sendable, Equatable {
    public var turns: [SummaryTurn]
    public var chunks: [SummaryChunk]
    public var estimatedTokens: Int

    public init(turns: [SummaryTurn], chunks: [SummaryChunk], estimatedTokens: Int) {
        self.turns = turns
        self.chunks = chunks
        self.estimatedTokens = estimatedTokens
    }

    public var isMapReduce: Bool { chunks.count > 1 }
}

public enum SummaryTranscript {
    public static let maxTurnCharacters = 1_800

    public static func timestamp(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
    }

    /// Estimates BPE token count from UTF-8 byte length (~4 chars/token for ASCII,
    /// ~2 chars/token for Cyrillic and other 2-byte scripts, ~1.33 chars/token for CJK).
    public static func estimateTokens(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        return max(1, (text.utf8.count + 3) / 4)
    }

    /// Returns the longest grapheme-aligned prefix whose estimated token count
    /// does not exceed `maxTokens`.
    public static func prefix(_ text: String, maxTokens: Int) -> String {
        guard maxTokens > 0, !text.isEmpty else { return "" }
        let byteLimit = maxTokens * 4
        if text.utf8.count <= byteLimit {
            return text
        }
        var usedBytes = 0
        var endIndex = text.startIndex
        for index in text.indices {
            let charBytes = text[index].utf8.count
            if usedBytes + charBytes > byteLimit {
                break
            }
            usedBytes += charBytes
            endIndex = text.index(after: index)
        }
        return String(text[..<endIndex])
    }

    public static func turns(
        transcript: Transcript,
        speakers: SpeakerRegistry?
    ) -> [SummaryTurn] {
        transcript.chronologicalSegments.compactMap { entry -> SummaryTurn? in
            let text = entry.segment.text
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let truncated = text.count > maxTurnCharacters
                ? String(text.prefix(maxTurnCharacters)) + "…"
                : text
            let speakerID = entry.segment.speaker ?? (entry.track == .mic ? "me" : "them")
            let speaker = speakers?.speaker(speakerID)?.displayName
                ?? SpeakerStore.defaultDisplayName(for: speakerID)
            return SummaryTurn(
                speaker: speaker,
                startTime: entry.segment.startTime,
                endTime: entry.segment.endTime,
                text: truncated
            )
        }
    }

    public static func plan(
        transcript: Transcript,
        speakers: SpeakerRegistry?,
        targetChunkTokens: Int = 6_000,
        overlapTurns: Int = 1
    ) -> SummaryPlan {
        let turns = turns(transcript: transcript, speakers: speakers)
        let target = max(512, targetChunkTokens)
        let overlap = max(0, overlapTurns)
        var chunks: [SummaryChunk] = []
        var current: [SummaryTurn] = []
        var currentTokens = 0

        func appendChunk() {
            guard !current.isEmpty else { return }
            let text = current.map(\.line).joined(separator: "\n")
            chunks.append(SummaryChunk(
                index: chunks.count,
                turns: current,
                text: text,
                estimatedTokens: estimateTokens(text)
            ))
        }

        for turn in turns {
            let turnTokens = estimateTokens(turn.line)
            if !current.isEmpty && currentTokens + turnTokens > target {
                appendChunk()
                current = Array(current.suffix(overlap))
                currentTokens = current.reduce(0) { $0 + estimateTokens($1.line) }
                if !current.isEmpty && currentTokens + turnTokens > target {
                    current = []
                    currentTokens = 0
                }
            }
            current.append(turn)
            currentTokens += turnTokens
        }
        if !current.isEmpty, chunks.last?.turns != current {
            appendChunk()
        }

        let total = chunks.reduce(0) { $0 + $1.estimatedTokens }
        return SummaryPlan(turns: turns, chunks: chunks, estimatedTokens: total)
    }
}

public enum SummaryJSONError: Error, LocalizedError, Sendable {
    case noObject
    case decoding(String)
    case emptySummary

    public var errorDescription: String? {
        switch self {
        case .noObject:
            return "model response did not contain a JSON object"
        case .decoding(let message):
            return "model JSON did not match the summary schema: \(message)"
        case .emptySummary:
            return "model returned an empty summary"
        }
    }
}

private struct SummaryResponse: Decodable {
    var summary: String
    var decisions: [String]
    var actionItems: [SummaryActionItem]
    var openQuestions: [String]

    enum CodingKeys: String, CodingKey {
        case summary
        case decisions
        case actionItems = "action_items"
        case openQuestions = "open_questions"
    }
}

public enum SummaryJSON {
    public static func decode(_ raw: String) throws -> (
        summary: String,
        decisions: [String],
        actionItems: [SummaryActionItem],
        openQuestions: [String]
    ) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = extractCandidateObjects(from: trimmed)
        guard !candidates.isEmpty else {
            throw SummaryJSONError.noObject
        }

        var lastError: SummaryJSONError = .noObject
        for candidate in candidates {
            guard let data = candidate.data(using: .utf8) else {
                lastError = .decoding("not UTF-8")
                continue
            }
            let decoded: SummaryResponse
            do {
                decoded = try JSONDecoder().decode(SummaryResponse.self, from: data)
            } catch {
                lastError = .decoding(error.localizedDescription)
                continue
            }
            let summary = decoded.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !summary.isEmpty else {
                throw SummaryJSONError.emptySummary
            }
            return (
                summary,
                decoded.decisions.map(clean),
                decoded.actionItems,
                decoded.openQuestions.map(clean)
            )
        }
        throw lastError
    }

    private static func extractCandidateObjects(from text: String) -> [String] {
        var fencedCandidates: [String] = []
        var cursor = text.startIndex
        while let openRange = text.range(of: "```", range: cursor..<text.endIndex) {
            var bodyStart = openRange.upperBound
            if let newline = text[bodyStart...].firstIndex(where: { $0 == "\n" || $0 == "\r" }) {
                let info = text[bodyStart..<newline]
                if !info.contains("{") {
                    bodyStart = text.index(after: newline)
                }
            }
            let body: Substring
            if let closeRange = text.range(of: "```", range: bodyStart..<text.endIndex) {
                body = text[bodyStart..<closeRange.lowerBound]
                cursor = closeRange.upperBound
            } else {
                body = text[bodyStart..<text.endIndex]
                cursor = text.endIndex
            }
            fencedCandidates.append(contentsOf: extractJSONObjects(from: body))
        }
        if !fencedCandidates.isEmpty {
            return fencedCandidates
        }
        return extractJSONObjects(from: text[...])
    }

    private static func extractJSONObjects(from slice: Substring) -> [String] {
        var objects: [String] = []
        var depth = 0
        var inString = false
        var escaped = false
        var start: Substring.Index?

        for index in slice.indices {
            let ch = slice[index]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
                continue
            }
            if ch == "\"" {
                inString = true
            } else if ch == "{" {
                if depth == 0 {
                    start = index
                }
                depth += 1
            } else if ch == "}" {
                if depth > 0 {
                    depth -= 1
                    if depth == 0, let objectStart = start {
                        objects.append(String(slice[objectStart...index]))
                        start = nil
                    }
                }
            }
        }

        if objects.isEmpty,
           let first = slice.firstIndex(of: "{"),
           let last = slice.lastIndex(of: "}"),
           first < last
        {
            objects.append(String(slice[first...last]))
        }
        return objects
    }

    private static func clean(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct SummaryValidationResult: Sendable, Equatable {
    public var errors: [String]
    public var warnings: [String]

    public init(errors: [String] = [], warnings: [String] = []) {
        self.errors = errors
        self.warnings = warnings
    }
}

public enum SummaryValidator {
    public static func validate(
        _ summary: MeetingSummary,
        transcript: Transcript,
        participants: [String]
    ) -> SummaryValidationResult {
        var errors: [String] = []
        var warnings: [String] = []
        if summary.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errors.append("summary must not be empty")
        }

        let segmentRanges = transcript.chronologicalSegments.map { entry -> ClosedRange<TimeInterval> in
            let start = entry.segment.startTime - 2
            let end = max(entry.segment.startTime, entry.segment.endTime) + 2
            return start...end
        }
        for (index, item) in summary.actionItems.enumerated() {
            let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty {
                errors.append("action_items[\(index)].text must not be empty")
            }
            guard let timestamp = item.timestamp, !timestamp.isEmpty else {
                errors.append("action_items[\(index)] must include a transcript timestamp")
                continue
            }
            guard let seconds = parseTimestamp(timestamp) else {
                errors.append("action_items[\(index)].timestamp '\(timestamp)' is not HH:MM:SS")
                continue
            }
            if !segmentRanges.contains(where: { $0.contains(seconds) }) {
                warnings.append("action_items[\(index)].timestamp \(timestamp) is not grounded in the transcript")
            }
            if let owner = item.owner,
               !owner.isEmpty,
               !participants.contains(where: { $0.caseInsensitiveCompare(owner) == .orderedSame }) {
                warnings.append("action item owner '\(owner)' is not in participants")
            }
            if let due = item.due, !due.isEmpty {
                warnings.append("action item due date '\(due)' was not verified")
            }
        }

        return SummaryValidationResult(errors: errors, warnings: warnings)
    }

    public static func parseTimestamp(_ value: String) -> TimeInterval? {
        let parts = value.split(separator: ":")
        guard parts.count == 3,
              let hours = Int(parts[0]),
              let minutes = Int(parts[1]),
              let seconds = Int(parts[2]),
              hours >= 0, minutes >= 0, seconds >= 0, minutes < 60, seconds < 60
        else {
            return nil
        }
        return TimeInterval(hours * 3600 + minutes * 60 + seconds)
    }
}

public enum SummaryPromptBuilder {
    public static let version = "phase5-v1"

    /// Canonical templates mirrored verbatim by `Prompts/summary-{system,map,final}.txt`
    /// and verified for exact parity in `SummaryPlanningTests`.
    public static let systemTemplate = """
    You are a precise local meeting assistant. Use only the supplied transcript.
    Never invent owners, dates, decisions, or action items. If a fact is not explicitly
    supported by the transcript, omit it. Every action item must include the exact
    transcript timestamp where it was discussed. Return valid JSON only when asked.
    """

    public static let mapTemplate = """
    Extract evidence from part {{part}} of {{total}} of a meeting.
    Preserve exact speaker names and [HH:MM:SS] timestamps. Do not summarize the whole
    meeting yet. Return concise plain-text bullets for: decisions, action items (with
    owner/date only if explicitly stated), open questions, and important facts.

    TRANSCRIPT PART:
    {{transcript}}
    """

    public static let finalTemplate = """
    Create the final meeting notes for the meeting below. Use only the evidence.
    Return JSON only, with exactly these keys:
    {
      "summary": "one paragraph",
      "decisions": ["..."],
      "action_items": [
        {"text": "...", "owner": null, "due": null, "timestamp": "HH:MM:SS"}
      ],
      "open_questions": ["..."]
    }

    Requirements:
    - Every action item must include a timestamp copied from the evidence.
    - owner and due may be null unless explicitly present in the evidence.
    - Do not invent facts. Prefer fewer, grounded items.
    - Keep the summary concise but complete.

    MEETING: {{title}}
    DATE: {{date}}
    PARTICIPANTS: {{participants}}

    {{evidence}}
    """

    public static func systemMessage() -> LLMMessage {
        LLMMessage(role: "system", content: systemTemplate)
    }

    public static func mapPrompt(chunk: SummaryChunk, totalChunks: Int) -> LLMMessage {
        LLMMessage(
            role: "user",
            content: renderTemplate(
                mapTemplate,
                values: [
                    "part": "\(chunk.index + 1)",
                    "total": "\(totalChunks)",
                    "transcript": chunk.text,
                ]
            )
        )
    }

    public static func finalPrompt(
        meeting: MeetingMetadata,
        participants: [String],
        mapNotes: [String],
        singleChunk: SummaryChunk?,
        validationErrors: [String] = []
    ) -> LLMMessage {
        let evidence: String
        if !mapNotes.isEmpty {
            evidence = "EVIDENCE NOTES:\n" + mapNotes.joined(separator: "\n\n")
        } else if let singleChunk {
            evidence = "TRANSCRIPT:\n" + singleChunk.text
        } else {
            evidence = "TRANSCRIPT: (unavailable)"
        }

        let base = renderTemplate(
            finalTemplate,
            values: [
                "title": meeting.title,
                "date": meeting.createdAt.formatted(date: .abbreviated, time: .shortened),
                "participants": participants.isEmpty ? "unknown" : participants.joined(separator: ", "),
                "evidence": evidence,
            ]
        )

        guard !validationErrors.isEmpty else {
            return LLMMessage(role: "user", content: base)
        }

        let retry = """

        The previous answer failed validation:
        \(validationErrors.map { "- \($0)" }.joined(separator: "\n"))
        Return a corrected JSON object only.
        """
        return LLMMessage(role: "user", content: base + "\n" + retry)
    }

    private static func renderTemplate(
        _ template: String,
        values: [String: String]
    ) -> String {
        var result = ""
        result.reserveCapacity(template.count)
        var cursor = template.startIndex
        while let open = template.range(of: "{{", range: cursor..<template.endIndex),
              let close = template.range(of: "}}", range: open.upperBound..<template.endIndex)
        {
            result.append(contentsOf: template[cursor..<open.lowerBound])
            let key = String(template[open.upperBound..<close.lowerBound])
            if let replacement = values[key] {
                result.append(replacement)
            } else {
                result.append(contentsOf: template[open.lowerBound..<close.upperBound])
            }
            cursor = close.upperBound
        }
        result.append(contentsOf: template[cursor..<template.endIndex])
        return result
    }
}
