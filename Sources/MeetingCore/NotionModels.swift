import Foundation

public struct NotionExportConfig: Sendable {
    public var token: String
    public var parentPageID: String
    public var apiVersion: String
    public var maxBlocksPerRequest: Int
    public var requestDelayNanoseconds: UInt64
    public var baseURL: URL

    public init(
        token: String,
        parentPageID: String,
        apiVersion: String = "2022-06-28",
        maxBlocksPerRequest: Int = 100,
        requestDelayNanoseconds: UInt64 = 350_000_000,
        baseURL: URL = URL(string: "https://api.notion.com/v1")!
    ) {
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        self.parentPageID = parentPageID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiVersion = apiVersion
        self.maxBlocksPerRequest = min(max(1, maxBlocksPerRequest), 100)
        self.requestDelayNanoseconds = requestDelayNanoseconds
        self.baseURL = baseURL
    }

    public var isConfigured: Bool {
        !token.isEmpty && !parentPageID.isEmpty
    }
}

public enum NotionExportError: Error, LocalizedError, Sendable {
    case notConfigured
    case invalidResponse
    case http(status: Int, message: String)
    case encodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Notion export needs an integration token and a parent page ID."
        case .invalidResponse:
            return "Notion returned an invalid response."
        case .http(let status, let message):
            return message.isEmpty
                ? "Notion request failed with HTTP \(status)."
                : "Notion request failed with HTTP \(status): \(message)"
        case .encodingFailed(let message):
            return "Could not build the Notion request: \(message)"
        }
    }
}

public struct NotionExportResult: Sendable {
    public var pageID: String
    public var url: URL
    public var blockCount: Int
    public var appendedBatches: Int

    public init(pageID: String, url: URL, blockCount: Int, appendedBatches: Int) {
        self.pageID = pageID
        self.url = url
        self.blockCount = blockCount
        self.appendedBatches = appendedBatches
    }
}

public protocol NotionTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (data: Data, statusCode: Int)
}

public struct URLSessionNotionTransport: NotionTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (data: Data, statusCode: Int) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw NotionExportError.invalidResponse
        }
        return (data, http.statusCode)
    }
}

// MARK: - Notion API payloads

struct NotionRichText: Encodable, Equatable {
    struct Text: Encodable, Equatable {
        let content: String
    }

    let type = "text"
    let text: Text

    init(_ content: String) {
        self.text = Text(content: content)
    }
}

struct NotionTextBlock: Encodable, Equatable {
    let richText: [NotionRichText]

    enum CodingKeys: String, CodingKey {
        case richText = "rich_text"
    }
}

struct NotionToDoBlock: Encodable, Equatable {
    let richText: [NotionRichText]
    let checked: Bool

    enum CodingKeys: String, CodingKey {
        case richText = "rich_text"
        case checked
    }
}

struct NotionEmptyBlock: Encodable, Equatable {}

struct NotionBlock: Encodable, Equatable {
    let object = "block"
    let type: String
    var paragraph: NotionTextBlock?
    var heading1: NotionTextBlock?
    var heading2: NotionTextBlock?
    var heading3: NotionTextBlock?
    var bulletedListItem: NotionTextBlock?
    var toDo: NotionToDoBlock?
    var quote: NotionTextBlock?
    var divider: NotionEmptyBlock?

    enum CodingKeys: String, CodingKey {
        case object
        case type
        case paragraph
        case heading1 = "heading_1"
        case heading2 = "heading_2"
        case heading3 = "heading_3"
        case bulletedListItem = "bulleted_list_item"
        case toDo = "to_do"
        case quote
        case divider
    }

    static func paragraph(_ text: String) -> NotionBlock {
        NotionBlock(
            type: "paragraph",
            paragraph: NotionTextBlock(richText: [NotionRichText(text)])
        )
    }

    static func heading2(_ text: String) -> NotionBlock {
        NotionBlock(
            type: "heading_2",
            heading2: NotionTextBlock(richText: [NotionRichText(text)])
        )
    }

    static func bullet(_ text: String) -> NotionBlock {
        NotionBlock(
            type: "bulleted_list_item",
            bulletedListItem: NotionTextBlock(richText: [NotionRichText(text)])
        )
    }

    static func toDo(_ text: String, checked: Bool = false) -> NotionBlock {
        NotionBlock(
            type: "to_do",
            toDo: NotionToDoBlock(
                richText: [NotionRichText(text)],
                checked: checked
            )
        )
    }

    static func quote(_ text: String) -> NotionBlock {
        NotionBlock(
            type: "quote",
            quote: NotionTextBlock(richText: [NotionRichText(text)])
        )
    }

    static var divider: NotionBlock {
        NotionBlock(type: "divider", divider: NotionEmptyBlock())
    }
}

struct NotionTitleProperty: Encodable {
    struct Item: Encodable {
        let type = "text"
        let text: NotionRichText.Text
    }

    let title: [Item]

    init(_ text: String) {
        self.title = [Item(text: NotionRichText.Text(content: text))]
    }
}

struct NotionPageRequest: Encodable {
    struct Parent: Encodable {
        let pageID: String

        enum CodingKeys: String, CodingKey {
            case pageID = "page_id"
        }
    }

    let parent: Parent
    let properties: [String: NotionTitleProperty]
    let children: [NotionBlock]
}

struct NotionChildrenRequest: Encodable {
    let children: [NotionBlock]
}

struct NotionPageResponse: Decodable {
    let id: String
    let url: String
}

struct NotionErrorResponse: Decodable {
    let code: String?
    let message: String?
}

// MARK: - Block builder

enum NotionBlockBuilder {
    static let richTextLimit = 1_900

    static func blocks(
        meeting: MeetingMetadata,
        summary: MeetingSummary?,
        transcript: Transcript?,
        speakers: SpeakerRegistry?
    ) -> [NotionBlock] {
        var blocks: [NotionBlock] = []

        if let summary {
            if !summary.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocks.append(.heading2("Summary"))
                blocks.append(contentsOf: split(summary.summary).map { .paragraph($0) })
            }

            if !summary.decisions.isEmpty {
                blocks.append(.heading2("Decisions"))
                for decision in summary.decisions {
                    blocks.append(contentsOf: split(decision).map { .bullet($0) })
                }
            }

            if !summary.actionItems.isEmpty {
                blocks.append(.heading2("Action items"))
                for item in summary.actionItems {
                    var text = item.text
                    if let owner = item.owner, !owner.isEmpty {
                        text += " — owner: \(owner)"
                    }
                    if let due = item.due, !due.isEmpty {
                        text += " — due: \(due)"
                    }
                    if let timestamp = item.timestamp, !timestamp.isEmpty {
                        text += " — \(timestamp)"
                    }
                    blocks.append(.toDo(text))
                }
            }

            if !summary.openQuestions.isEmpty {
                blocks.append(.heading2("Open questions"))
                for question in summary.openQuestions {
                    blocks.append(contentsOf: split(question).map { .bullet($0) })
                }
            }
        }

        if let transcript, !transcript.chronologicalSegments.isEmpty {
            if !blocks.isEmpty {
                blocks.append(.divider)
            }
            blocks.append(.heading2("Transcript"))
            for entry in transcript.chronologicalSegments {
                let speakerID = entry.segment.speaker
                    ?? (entry.track == .mic ? "me" : "them")
                let speaker = speakers?.speaker(speakerID)?.displayName
                    ?? SpeakerStore.defaultDisplayName(for: speakerID)
                let stamp = timeString(entry.segment.startTime)
                let text = "[\(stamp)] \(speaker): \(entry.segment.text)"
                blocks.append(contentsOf: split(text).map { .paragraph($0) })
            }
        }

        if blocks.isEmpty {
            blocks.append(.paragraph("No transcript or summary is available yet."))
        }
        return blocks
    }

    static func split(_ text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > richTextLimit else { return [trimmed] }

        var chunks: [String] = []
        var remaining = trimmed
        while remaining.count > richTextLimit {
            let limitIndex = remaining.index(remaining.startIndex, offsetBy: richTextLimit)
            let prefix = remaining[..<limitIndex]
            let splitIndex = prefix.lastIndex(where: { $0 == " " || $0 == "\n" })
                ?? limitIndex
            let chunk = String(remaining[..<splitIndex])
            if !chunk.isEmpty {
                chunks.append(chunk)
            }
            remaining = String(remaining[remaining.index(after: splitIndex)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !remaining.isEmpty {
            chunks.append(remaining)
        }
        return chunks.isEmpty ? [""] : chunks
    }

    private static func timeString(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(
            format: "%02d:%02d:%02d",
            total / 3_600,
            (total % 3_600) / 60,
            total % 60
        )
    }
}
