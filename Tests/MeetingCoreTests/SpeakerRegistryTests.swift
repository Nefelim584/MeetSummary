import Foundation
@testable import MeetingCore
import Testing

@Suite("Speaker registry")
struct SpeakerRegistryTests {
    @Test func mergePreservesUserNameAndColor() {
        let meetingID = UUID()
        let existing = SpeakerRegistry(
            meetingID: meetingID,
            speakers: [
                SpeakerInfo(
                    id: "spk_0",
                    displayName: "Alice",
                    color: "#123456",
                    track: .system,
                    firstSeen: 1
                ),
            ]
        )
        let new = [
            SpeakerInfo(
                id: "spk_0",
                displayName: "Speaker 1",
                color: SpeakerStore.color(forIndex: 0),
                track: .system,
                firstSeen: 2
            ),
            SpeakerInfo(
                id: "spk_1",
                displayName: "Speaker 2",
                color: SpeakerStore.color(forIndex: 1),
                track: .system,
                firstSeen: 3
            ),
        ]

        let merged = SpeakerStore.merged(
            existing: existing,
            meetingID: meetingID,
            newSpeakers: new
        )

        #expect(merged.speaker("spk_0")?.displayName == "Alice")
        #expect(merged.speaker("spk_0")?.color == "#123456")
        #expect(merged.speaker("spk_0")?.firstSeen == 2)
        #expect(merged.speaker("spk_1")?.displayName == "Speaker 2")
    }

    @Test func mergeIsStableAcrossRepeatedRuns() {
        let meetingID = UUID()
        let first = SpeakerStore.merged(
            existing: nil,
            meetingID: meetingID,
            newSpeakers: [
                SpeakerInfo(id: "spk_0", displayName: "Speaker 1", color: "", track: .system),
            ]
        )
        var renamed = first
        renamed.speakers[0].displayName = "Bob"

        let second = SpeakerStore.merged(
            existing: renamed,
            meetingID: meetingID,
            newSpeakers: [
                SpeakerInfo(id: "spk_0", displayName: "Speaker 1", color: "", track: .system),
            ]
        )

        #expect(second.speaker("spk_0")?.displayName == "Bob")
        #expect(second.speaker("spk_0")?.color == first.speaker("spk_0")?.color)
    }

    @Test func renamePersistsToDisk() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let meetingID = UUID()
        let registry = SpeakerRegistry(
            meetingID: meetingID,
            speakers: [
                SpeakerInfo(id: "spk_0", displayName: "Speaker 1", color: "#000001"),
            ]
        )
        try SpeakerStore.write(registry, to: directory)

        let renamed = try SpeakerStore.rename(
            speakerID: "spk_0",
            displayName: "  Alice  ",
            in: directory
        )

        #expect(renamed.speaker("spk_0")?.displayName == "Alice")
        let loaded = try SpeakerStore.load(from: directory)
        #expect(loaded.speaker("spk_0")?.displayName == "Alice")
    }

    @Test func canonicalIDsFollowFirstAppearance() {
        let turns = [
            DiarizationTurn(speakerID: "B", startTime: 2, endTime: 3, confidence: 0.8),
            DiarizationTurn(speakerID: "A", startTime: 1, endTime: 2, confidence: 0.9),
        ]

        let (canonical, speakers) = SpeakerIDMapper.canonicalize(
            turns,
            prefix: "spk_",
            track: .system,
            startOffset: 5
        )

        #expect(canonical.map(\.speakerID) == ["spk_0", "spk_1"])
        #expect(speakers.map(\.id) == ["spk_0", "spk_1"])
        #expect(speakers.map(\.firstSeen) == [6, 7])
        #expect(speakers[0].displayName == "Speaker 1")
        #expect(speakers[1].color == SpeakerStore.color(forIndex: 1))
    }

    @Test func defaultDisplayNames() {
        #expect(SpeakerStore.defaultDisplayName(for: "me") == "Me")
        #expect(SpeakerStore.defaultDisplayName(for: "them") == "Them")
        #expect(SpeakerStore.defaultDisplayName(for: "mic_spk_2") == "Mic Speaker 3")
        #expect(SpeakerStore.defaultDisplayName(for: "spk_4") == "Speaker 5")
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummarySpeakerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
