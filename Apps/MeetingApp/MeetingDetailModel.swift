import Foundation
import MeetingCore
import Observation

enum MeetingDetailTab: String, CaseIterable, Identifiable {
    case overview
    case transcript
    case summary

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

@MainActor
@Observable
final class MeetingDetailModel {
    var meeting: LibraryMeeting?
    var metadata: MeetingMetadata?
    var transcript: Transcript?
    var registry: SpeakerRegistry?
    var summary: MeetingSummary?
    var isLoading = false
    var errorMessage: String?
    var searchText = ""
    var tab: MeetingDetailTab = .overview

    @ObservationIgnored private var library: MeetingLibrary?
    @ObservationIgnored private var paths: Paths?

    var filteredSegments: [(track: TrackKind, segment: TranscriptSegment)] {
        guard let transcript else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return transcript.chronologicalSegments.compactMap { entry in
            guard query.isEmpty
                || entry.segment.text.lowercased().contains(query)
                || displayName(for: entry.segment.speaker ?? "them").lowercased().contains(query)
            else {
                return nil
            }
            return (entry.track, entry.segment)
        }
    }

    func load(record: LibraryMeeting, paths: Paths, library: MeetingLibrary?) async {
        self.library = library
        self.paths = paths
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let metadata = try MeetingMetadataStore.load(
                id: record.id,
                in: paths.recordings
            )
            self.metadata = metadata
            self.meeting = record
            let directory = URL(fileURLWithPath: metadata.directory, isDirectory: true)
            transcript = try? TranscriptStore.load(from: directory)
            registry = SpeakerStore.loadIfPresent(from: directory)
            summary = SummaryStore.loadIfPresent(from: directory)
        } catch {
            errorMessage = "Could not load this meeting: \(error.localizedDescription)"
        }
    }

    func displayName(for speakerID: String) -> String {
        registry?.speaker(speakerID)?.displayName
            ?? SpeakerStore.defaultDisplayName(for: speakerID)
    }

    func colorHex(for speakerID: String) -> String {
        registry?.speaker(speakerID)?.color
            ?? SpeakerStore.color(forIndex: 0)
    }

    func saveSpeakerName(speakerID: String, name: String) async {
        guard let metadata, let library else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            _ = try SpeakerStore.rename(
                speakerID: speakerID,
                displayName: trimmed,
                in: URL(fileURLWithPath: metadata.directory, isDirectory: true)
            )
            try library.refresh(meeting: metadata)
            try MeetingExportService.refreshExisting(meeting: metadata, library: library)
            registry = SpeakerStore.loadIfPresent(
                from: URL(fileURLWithPath: metadata.directory, isDirectory: true)
            )
        } catch {
            errorMessage = "Could not rename speaker: \(error.localizedDescription)"
        }
    }
}
