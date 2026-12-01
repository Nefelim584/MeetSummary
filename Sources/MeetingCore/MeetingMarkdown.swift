import Foundation

public struct MeetingExportOptions: Sendable {
    public var vaultDirectory: URL
    public var outputURL: URL?
    public var generatedAt: Date
    public var deleteAudio: Bool

    public init(
        vaultDirectory: URL,
        outputURL: URL? = nil,
        generatedAt: Date = Date(),
        deleteAudio: Bool = false
    ) {
        self.vaultDirectory = vaultDirectory
        self.outputURL = outputURL
        self.generatedAt = generatedAt
        self.deleteAudio = deleteAudio
    }
}

public struct MeetingExportResult: Sendable {
    public var notesURL: URL
    public var exportURL: URL
    public var deletedAudio: [URL]

    public init(notesURL: URL, exportURL: URL, deletedAudio: [URL]) {
        self.notesURL = notesURL
        self.exportURL = exportURL
        self.deletedAudio = deletedAudio
    }
}

public enum MeetingMarkdown {
    public static let exportFolderName = "MeetSummary"

    public static func render(
        meeting: MeetingMetadata,
        transcript: Transcript?,
        speakers: SpeakerRegistry?,
        generatedAt: Date,
        summary: MeetingSummary? = nil
    ) -> String {
        let title = displayTitle(meeting.title)
        let participantNames = resolvedParticipants(
            transcript: transcript,
            speakers: speakers
        )
        let dateFormatter = ISO8601DateFormatter()
        dateFormatter.formatOptions = [.withInternetDateTime]

        var lines: [String] = []
        lines.append("---")
        lines.append("title: \"\(yamlEscaped(title))\"")
        lines.append("date: \(dateFormatter.string(from: meeting.createdAt))")
        lines.append("duration: \"\(durationString(meeting.durationSeconds))\"")
        lines.append("meeting_id: \"\(meeting.id.uuidString)\"")
        lines.append("source: MeetSummary")
        if participantNames.isEmpty {
            lines.append("participants: []")
        } else {
            lines.append("participants:")
            for name in participantNames {
                lines.append("  - \"\(yamlEscaped(name))\"")
            }
        }
        lines.append("tags:")
        lines.append("  - meeting")
        lines.append("  - meetsummary")
        lines.append("---")
        lines.append("")
        lines.append("# \(title)")
        lines.append("")
        lines.append("## Summary")
        lines.append("")
        if let summary, !summary.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append(summary.summary.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            lines.append("_Not generated yet._")
        }
        if let summary, summary.fallback {
            lines.append("")
            lines.append("> Warning: the model did not return the structured summary; this is the raw fallback.")
        }
        lines.append("")
        lines.append("## Decisions")
        lines.append("")
        if let decisions = summary?.decisions, !decisions.isEmpty {
            for decision in decisions {
                lines.append("- \(decision)")
            }
        } else {
            lines.append("_None captured yet._")
        }
        lines.append("")
        lines.append("## Action items")
        lines.append("")
        if let items = summary?.actionItems, !items.isEmpty {
            for item in items {
                var line = "- [ ] \(item.text)"
                var meta: [String] = []
                if let timestamp = item.timestamp, !timestamp.isEmpty {
                    meta.append("timestamp \(timestamp)")
                }
                if let owner = item.owner, !owner.isEmpty {
                    meta.append("owner \(owner)")
                }
                if let due = item.due, !due.isEmpty {
                    meta.append("due \(due)")
                }
                if !meta.isEmpty {
                    line += " — " + meta.joined(separator: ", ")
                }
                lines.append(line)
            }
        } else {
            lines.append("- [ ] _None captured yet._")
        }
        lines.append("")
        lines.append("## Open questions")
        lines.append("")
        if let questions = summary?.openQuestions, !questions.isEmpty {
            for question in questions {
                lines.append("- \(question)")
            }
        } else {
            lines.append("_None captured yet._")
        }
        lines.append("")
        lines.append("## Transcript")
        lines.append("")

        if let transcript {
            let entries = transcript.chronologicalSegments
            if entries.isEmpty {
                lines.append("_No speech transcribed._")
            } else {
                for entry in entries {
                    let speaker = speakerName(for: entry.segment, track: entry.track, registry: speakers)
                    let text = entry.segment.text
                        .replacingOccurrences(of: "\r\n", with: " ")
                        .replacingOccurrences(of: "\n", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    lines.append(
                        "**[\(timestamp(entry.segment.startTime))] \(speaker):** \(text)"
                    )
                    lines.append("")
                }
            }
        } else {
            lines.append("_Transcript not available._")
        }

        lines.append("")
        lines.append("<!-- generated by MeetSummary at \(dateFormatter.string(from: generatedAt)) -->")
        lines.append("")
        return lines.joined(separator: "\n")
    }

    public static func filename(for meeting: MeetingMetadata) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let date = formatter.string(from: meeting.createdAt)
        return "\(date) \(sanitize(meeting.title)).md"
    }

    public static func sanitize(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let replaced = raw.unicodeScalars.map { scalar -> Character in
            forbidden.contains(scalar) ? "-" : Character(scalar)
        }
        var value = String(replaced)
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        value = value.split(whereSeparator: { $0 == " " }).joined(separator: " ")
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasPrefix(".") {
            value.removeFirst()
        }
        if value.isEmpty {
            value = "Meeting"
        }
        if value.count > 100 {
            value = String(value.prefix(100)).trimmingCharacters(in: .whitespaces)
        }
        return value.isEmpty ? "Meeting" : value
    }

    public static func writeAtomically(
        _ content: String,
        to url: URL
    ) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        guard let data = content.data(using: .utf8) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        try data.write(to: url, options: .atomic)
    }

    public static func resolvedParticipants(
        transcript: Transcript?,
        speakers: SpeakerRegistry?
    ) -> [String] {
        if let speakers, !speakers.speakers.isEmpty {
            return speakers.speakers.map(\.displayName)
        }
        guard let transcript else { return [] }
        var order: [String] = []
        for track in transcript.tracks {
            for segment in track.segments {
                let ids = [segment.speaker].compactMap { $0 }
                    + segment.words.compactMap(\.speaker)
                for id in ids where !order.contains(id) {
                    order.append(id)
                }
            }
        }
        return order.map(SpeakerStore.defaultDisplayName(for:))
    }

    public static func speakerName(
        for segment: TranscriptSegment,
        track: TrackKind,
        registry: SpeakerRegistry?
    ) -> String {
        let id = segment.speaker ?? (track == .mic ? "me" : "them")
        if let name = registry?.speaker(id)?.displayName, !name.isEmpty {
            return name
        }
        return SpeakerStore.defaultDisplayName(for: id)
    }

    public static func timestamp(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
    }

    public static func durationString(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total >= 3600 {
            return String(format: "%02d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private static func displayTitle(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Meeting" : trimmed
    }

    private static func yamlEscaped(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }
}

public enum MeetingExportService {
    public static func export(
        meeting: MeetingMetadata,
        library: MeetingLibrary,
        options: MeetingExportOptions
    ) throws -> MeetingExportResult {
        let directory = URL(fileURLWithPath: meeting.directory, isDirectory: true)
        let transcript = try? TranscriptStore.load(from: directory)
        let speakers = SpeakerStore.loadIfPresent(from: directory)
        let summary = SummaryStore.loadIfPresent(from: directory)
        let content = MeetingMarkdown.render(
            meeting: meeting,
            transcript: transcript,
            speakers: speakers,
            generatedAt: options.generatedAt,
            summary: summary
        )

        let notesURL = directory.appendingPathComponent("notes.md", isDirectory: false)
        try MeetingMarkdown.writeAtomically(content, to: notesURL)

        let target = try resolveExportTarget(
            meeting: meeting,
            options: options
        )
        try MeetingMarkdown.writeAtomically(content, to: target)

        try library.recordExport(
            meetingID: meeting.id,
            path: target,
            notesPath: notesURL
        )

        var deleted: [URL] = []
        if options.deleteAudio {
            for track in meeting.tracks {
                let audio = directory.appendingPathComponent(track.fileName, isDirectory: false)
                if FileManager.default.fileExists(atPath: audio.path) {
                    try FileManager.default.removeItem(at: audio)
                    deleted.append(audio)
                }
            }
        }

        return MeetingExportResult(
            notesURL: notesURL,
            exportURL: target,
            deletedAudio: deleted
        )
    }

    /// Write notes.md after a summary, and refresh an existing vault export.
    @discardableResult
    public static func writeNotes(
        meeting: MeetingMetadata,
        library: MeetingLibrary
    ) throws -> URL {
        let directory = URL(fileURLWithPath: meeting.directory, isDirectory: true)
        let notes = directory.appendingPathComponent("notes.md", isDirectory: false)
        let transcript = try? TranscriptStore.load(from: directory)
        let speakers = SpeakerStore.loadIfPresent(from: directory)
        let summary = SummaryStore.loadIfPresent(from: directory)
        let content = MeetingMarkdown.render(
            meeting: meeting,
            transcript: transcript,
            speakers: speakers,
            generatedAt: Date(),
            summary: summary
        )
        try MeetingMarkdown.writeAtomically(content, to: notes)
        try library.refresh(meeting: meeting)

        if let exportPath = try library.meeting(id: meeting.id)?.artifact(.export)?.path {
            let exportURL = URL(fileURLWithPath: exportPath, isDirectory: false)
            if !FileManager.default.fileExists(atPath: exportURL.path)
                || isOwnExport(exportURL, meetingID: meeting.id) {
                try MeetingMarkdown.writeAtomically(content, to: exportURL)
                try library.recordExport(
                    meetingID: meeting.id,
                    path: exportURL,
                    notesPath: notes
                )
            }
        }
        return notes
    }

    /// Regenerate notes.md and a previously recorded export, if either exists.
    @discardableResult
    public static func refreshExisting(
        meeting: MeetingMetadata,
        library: MeetingLibrary
    ) throws -> [URL] {
        let directory = URL(fileURLWithPath: meeting.directory, isDirectory: true)
        let notes = directory.appendingPathComponent("notes.md", isDirectory: false)
        let existing = try library.meeting(id: meeting.id)
        let exportPath = existing?.artifact(.export)?.path
        guard FileManager.default.fileExists(atPath: notes.path) || exportPath != nil else {
            return []
        }

        let transcript = try? TranscriptStore.load(from: directory)
        let speakers = SpeakerStore.loadIfPresent(from: directory)
        let summary = SummaryStore.loadIfPresent(from: directory)
        let content = MeetingMarkdown.render(
            meeting: meeting,
            transcript: transcript,
            speakers: speakers,
            generatedAt: Date(),
            summary: summary
        )
        try MeetingMarkdown.writeAtomically(content, to: notes)
        var refreshed = [notes]
        if let exportPath {
            let exportURL = URL(fileURLWithPath: exportPath, isDirectory: false)
            // If the user replaced our export with their own file, do not overwrite it.
            if !FileManager.default.fileExists(atPath: exportURL.path)
                || isOwnExport(exportURL, meetingID: meeting.id) {
                try MeetingMarkdown.writeAtomically(content, to: exportURL)
                refreshed.append(exportURL)
                try library.recordExport(
                    meetingID: meeting.id,
                    path: exportURL,
                    notesPath: notes
                )
            }
        }
        return refreshed
    }

    private static func resolveExportTarget(
        meeting: MeetingMetadata,
        options: MeetingExportOptions
    ) throws -> URL {
        if let outputURL = options.outputURL {
            try FileManager.default.createDirectory(
                at: outputURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            return try uniqueTarget(outputURL, meetingID: meeting.id)
        }

        let folder = options.vaultDirectory
            .appendingPathComponent(MeetingMarkdown.exportFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let desired = folder.appendingPathComponent(
            MeetingMarkdown.filename(for: meeting),
            isDirectory: false
        )
        return try uniqueTarget(desired, meetingID: meeting.id)
    }

    private static func uniqueTarget(_ desired: URL, meetingID: UUID) throws -> URL {
        if !FileManager.default.fileExists(atPath: desired.path) {
            return desired
        }
        if isOwnExport(desired, meetingID: meetingID) {
            return desired
        }
        let base = desired.deletingPathExtension()
        let ext = desired.pathExtension.isEmpty ? "md" : desired.pathExtension
        for index in 2...999 {
            let candidate = URL(fileURLWithPath: "\(base.path) (\(index)).\(ext)")
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            if isOwnExport(candidate, meetingID: meetingID) {
                return candidate
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    private static func isOwnExport(_ url: URL, meetingID: UUID) -> Bool {
        guard
            let handle = try? FileHandle(forReadingFrom: url),
            let prefix = try? handle.read(upToCount: 4096),
            let text = String(data: prefix, encoding: .utf8)
        else {
            return false
        }
        return text.contains("source: MeetSummary")
            && text.contains("meeting_id: \"\(meetingID.uuidString)\"")
    }
}

public struct StorageMeetingUsage: Codable, Sendable, Equatable {
    public var id: UUID
    public var title: String
    public var directoryBytes: Int64
    public var audioBytes: Int64

    public init(id: UUID, title: String, directoryBytes: Int64, audioBytes: Int64) {
        self.id = id
        self.title = title
        self.directoryBytes = directoryBytes
        self.audioBytes = audioBytes
    }
}

public struct StorageReport: Codable, Sendable, Equatable {
    public var databaseBytes: Int64
    public var recordingsBytes: Int64
    public var audioBytes: Int64
    public var exportBytes: Int64
    public var meetingCount: Int
    public var meetings: [StorageMeetingUsage]

    public init(
        databaseBytes: Int64,
        recordingsBytes: Int64,
        audioBytes: Int64,
        exportBytes: Int64,
        meetingCount: Int,
        meetings: [StorageMeetingUsage]
    ) {
        self.databaseBytes = databaseBytes
        self.recordingsBytes = recordingsBytes
        self.audioBytes = audioBytes
        self.exportBytes = exportBytes
        self.meetingCount = meetingCount
        self.meetings = meetings
    }
}

public enum StorageUsage {
    public static func report(library: MeetingLibrary) throws -> StorageReport {
        let meetings = try library.meetings()
        var usage: [StorageMeetingUsage] = []
        var recordingsBytes: Int64 = 0
        var audioBytes: Int64 = 0
        var exportBytes: Int64 = 0

        for meeting in meetings {
            let directory = URL(fileURLWithPath: meeting.directory, isDirectory: true)
            let directorySize = directorySize(directory)
            let audio = meeting.tracks.reduce(Int64(0)) { total, track in
                total + fileSize(directory.appendingPathComponent(track.fileName))
            }
            recordingsBytes += directorySize
            audioBytes += audio
            usage.append(
                StorageMeetingUsage(
                    id: meeting.id,
                    title: meeting.title,
                    directoryBytes: directorySize,
                    audioBytes: audio
                )
            )
            if let export = meeting.artifact(.export)?.path {
                exportBytes += fileSize(URL(fileURLWithPath: export))
            }
        }

        return StorageReport(
            databaseBytes: fileSize(library.databaseURL),
            recordingsBytes: recordingsBytes,
            audioBytes: audioBytes,
            exportBytes: exportBytes,
            meetingCount: meetings.count,
            meetings: usage.sorted { $0.directoryBytes > $1.directoryBytes }
        )
    }

    public static func fileSize(_ url: URL) -> Int64 {
        guard
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            let number = attributes[.size] as? NSNumber
        else {
            return 0
        }
        return number.int64Value
    }

    private static func directorySize(_ url: URL) -> Int64 {
        guard FileManager.default.fileExists(atPath: url.path) else { return 0 }
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard
                let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                values.isRegularFile == true,
                let size = values.fileSize
            else {
                continue
            }
            total += Int64(size)
        }
        return total
    }
}
