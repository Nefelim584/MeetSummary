import Foundation

public struct NotionExportService: Sendable {
    public let config: NotionExportConfig
    private let transport: any NotionTransport

    public init(
        config: NotionExportConfig,
        transport: any NotionTransport = URLSessionNotionTransport()
    ) {
        self.config = config
        self.transport = transport
    }

    public func export(
        meeting: MeetingMetadata,
        summary: MeetingSummary?,
        transcript: Transcript?,
        speakers: SpeakerRegistry?
    ) async throws -> NotionExportResult {
        guard config.isConfigured else {
            throw NotionExportError.notConfigured
        }

        let blocks = NotionBlockBuilder.blocks(
            meeting: meeting,
            summary: summary,
            transcript: transcript,
            speakers: speakers
        )
        let batches = chunk(blocks)
        let page = try await createPage(
            title: meeting.title,
            children: batches.first ?? []
        )

        var appended = 0
        for batch in batches.dropFirst() {
            try await append(pageID: page.id, children: batch)
            appended += 1
            if config.requestDelayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: config.requestDelayNanoseconds)
            }
        }

        guard let url = URL(string: page.url) else {
            throw NotionExportError.invalidResponse
        }
        return NotionExportResult(
            pageID: page.id,
            url: url,
            blockCount: blocks.count,
            appendedBatches: appended
        )
    }

    private func createPage(
        title: String,
        children: [NotionBlock]
    ) async throws -> NotionPageResponse {
        var request = makeRequest(path: "pages", method: "POST")
        let body = NotionPageRequest(
            parent: NotionPageRequest.Parent(pageID: config.parentPageID),
            properties: ["title": NotionTitleProperty(title)],
            children: children
        )
        request.httpBody = try encode(body)

        let (data, status) = try await transport.send(request)
        try validate(data: data, status: status)
        return try decode(NotionPageResponse.self, from: data)
    }

    private func append(pageID: String, children: [NotionBlock]) async throws {
        var request = makeRequest(
            path: "blocks/\(pageID)/children",
            method: "PATCH"
        )
        request.httpBody = try encode(NotionChildrenRequest(children: children))

        let (data, status) = try await transport.send(request)
        try validate(data: data, status: status)
    }

    private func makeRequest(path: String, method: String) -> URLRequest {
        let url = path
            .split(separator: "/")
            .reduce(config.baseURL) { partial, component in
                partial.appendingPathComponent(String(component))
            }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        request.setValue(config.apiVersion, forHTTPHeaderField: "Notion-Version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        do {
            return try JSONEncoder().encode(value)
        } catch {
            throw NotionExportError.encodingFailed(error.localizedDescription)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw NotionExportError.invalidResponse
        }
    }

    private func validate(data: Data, status: Int) throws {
        guard (200..<300).contains(status) else {
            let decoded = try? JSONDecoder().decode(NotionErrorResponse.self, from: data)
            let message = decoded?.message
                ?? String(data: data.prefix(300), encoding: .utf8)
                ?? ""
            throw NotionExportError.http(status: status, message: message)
        }
    }

    private func chunk(_ blocks: [NotionBlock]) -> [[NotionBlock]] {
        guard !blocks.isEmpty else { return [[]] }
        var batches: [[NotionBlock]] = []
        var index = 0
        while index < blocks.count {
            let end = min(index + config.maxBlocksPerRequest, blocks.count)
            batches.append(Array(blocks[index..<end]))
            index = end
        }
        return batches
    }
}
