import Foundation
import MeetingCore
import Observation

public enum MeetingDetailTab: String, CaseIterable, Identifiable, Sendable {
    case overview
    case transcript
    case summary

    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

@MainActor
@Observable
public final class MeetingDetailModel {
    public var meeting: LibraryMeeting?
    public var metadata: MeetingMetadata?
    public private(set) var availableAudioTracks: Set<TrackKind> = []
    public var transcript: Transcript?
    public var registry: SpeakerRegistry?
    public var summary: MeetingSummary?
    public var isLoading = false
    public var errorMessage: String?
    public var searchText = ""
    public var tab: MeetingDetailTab = .overview

    @ObservationIgnored private var library: MeetingLibrary?
    @ObservationIgnored private var loadGeneration: UInt64 = 0

    public init() {}

    public var filteredSegments: [(track: TrackKind, segment: TranscriptSegment)] {
        guard let transcript else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return transcript.chronologicalSegments.compactMap { entry in
            let speakerID = entry.segment.speaker ?? (entry.track == .mic ? "me" : "them")
            guard query.isEmpty
                || entry.segment.text.lowercased().contains(query)
                || displayName(for: speakerID).lowercased().contains(query)
            else {
                return nil
            }
            return (entry.track, entry.segment)
        }
    }

    public func load(record: LibraryMeeting, paths: Paths, library: MeetingLibrary?) async {
        self.library = library
        loadGeneration &+= 1
        let activeGeneration = loadGeneration
        isLoading = true
        errorMessage = nil
        defer {
            if loadGeneration == activeGeneration {
                isLoading = false
            }
        }

        let recordID = record.id
        let recordingsDir = paths.recordings
        do {
            let loaded = try await Task.detached(priority: .userInitiated) {
                let metadata = try MeetingMetadataStore.load(id: recordID, in: recordingsDir)
                let directory = metadata.resolvedDirectory()
                let transcript = try? TranscriptStore.load(from: directory)
                let registry = SpeakerStore.loadIfPresent(from: directory)
                let summary = SummaryStore.loadIfPresent(from: directory)
                return (metadata, transcript, registry, summary, metadata.availableAudioTracks)
            }.value

            guard loadGeneration == activeGeneration else { return }
            self.metadata = loaded.0
            self.meeting = record
            self.transcript = loaded.1
            self.registry = loaded.2
            self.summary = loaded.3
            self.availableAudioTracks = loaded.4
        } catch {
            guard loadGeneration == activeGeneration else { return }
            errorMessage = "Could not load this meeting: \(error.localizedDescription)"
        }
    }

    public func displayName(for speakerID: String) -> String {
        registry?.speaker(speakerID)?.displayName
            ?? SpeakerStore.defaultDisplayName(for: speakerID)
    }

    public func colorHex(for speakerID: String) -> String {
        registry?.speaker(speakerID)?.color
            ?? SpeakerStore.color(forIndex: 0)
    }

    @discardableResult
    public func saveSpeakerName(speakerID: String, name: String) async -> Bool {
        guard let metadata, let library else { return false }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        do {
            let updatedRegistry = try await Task.detached(priority: .userInitiated) {
                let directory = metadata.resolvedDirectory()
                _ = try SpeakerStore.rename(
                    speakerID: speakerID,
                    displayName: trimmed,
                    in: directory
                )
                try library.refresh(meeting: metadata)
                try MeetingExportService.refreshExisting(meeting: metadata, library: library)
                return SpeakerStore.loadIfPresent(from: directory)
            }.value
            registry = updatedRegistry
            return true
        } catch {
            errorMessage = "Could not rename speaker: \(error.localizedDescription)"
            return false
        }
    }
}
