import Foundation
import MeetingCore

struct Phase4Fixture {
    static let meetingID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
    static let createdAt = Date(timeIntervalSince1970: 1_796_119_200) // 2026-12-01T10:00:00Z
    static let generatedAt = Date(timeIntervalSince1970: 1_796_126_400) // 2026-12-01T12:00:00Z

    let root: URL
    let paths: Paths
    let meeting: MeetingMetadata
    let transcript: Transcript
    let registry: SpeakerRegistry
    let library: MeetingLibrary

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryPhase4-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let recordings = root.appendingPathComponent("Recordings", isDirectory: true)
        let models = root.appendingPathComponent("Models", isDirectory: true)
        let logs = root.appendingPathComponent("Logs", isDirectory: true)
        let vault = root.appendingPathComponent("Vault", isDirectory: true)
        paths = Paths(
            appSupport: root,
            recordings: recordings,
            models: models,
            logs: logs,
            vault: vault
        )

        let directory = recordings.appendingPathComponent(Self.meetingID.uuidString, isDirectory: true)
        meeting = MeetingMetadata(
            id: Self.meetingID,
            title: "Planning / Review",
            createdAt: Self.createdAt,
            updatedAt: Self.createdAt.addingTimeInterval(30),
            macOSVersion: "26.0",
            status: .finished,
            durationSeconds: 3725,
            directory: directory.path,
            tracks: [
                AudioTrackMetadata(
                    kind: .mic,
                    fileName: "mic.wav",
                    sampleRate: 16_000,
                    channelCount: 1,
                    durationSeconds: 3725,
                    firstHostTime: nil,
                    startOffsetSeconds: 0
                ),
                AudioTrackMetadata(
                    kind: .system,
                    fileName: "system.wav",
                    sampleRate: 16_000,
                    channelCount: 1,
                    durationSeconds: 3725,
                    firstHostTime: nil,
                    startOffsetSeconds: 0
                ),
            ]
        )
        transcript = Self.makeTranscript(meeting: meeting)
        registry = SpeakerRegistry(
            meetingID: Self.meetingID,
            speakers: [
                SpeakerInfo(
                    id: "me",
                    displayName: "Nefelim",
                    color: SpeakerStore.color(forIndex: 0),
                    track: .mic,
                    firstSeen: 4
                ),
                SpeakerInfo(
                    id: "spk_0",
                    displayName: "Alice",
                    color: SpeakerStore.color(forIndex: 1),
                    track: .system,
                    firstSeen: 1.5
                ),
            ]
        )

        try MeetingMetadataStore.write(meeting, to: directory)
        try TranscriptStore.write(transcript, to: directory)
        try SpeakerStore.write(registry, to: directory)
        try Data("mic".utf8).write(to: directory.appendingPathComponent("mic.wav"))
        try Data("system".utf8).write(to: directory.appendingPathComponent("system.wav"))

        library = try MeetingLibrary(paths: paths)
        try library.syncFromDisk(recordingsDirectory: recordings)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }

    var meetingDirectory: URL {
        URL(fileURLWithPath: meeting.directory, isDirectory: true)
    }

    var notesURL: URL {
        meetingDirectory.appendingPathComponent("notes.md")
    }

    private static func makeTranscript(meeting: MeetingMetadata) -> Transcript {
        let systemWord = TranscriptWord(
            id: "system-0-0",
            text: "Hello team.",
            startTime: 1.5,
            endTime: 3.0,
            confidence: 0.95,
            speaker: "spk_0",
            speakerConfidence: 1,
            overlapRatio: 0
        )
        let micWord = TranscriptWord(
            id: "mic-0-0",
            text: "Hi, thanks.",
            startTime: 4.0,
            endTime: 5.0,
            confidence: 0.95,
            speaker: "me",
            speakerConfidence: 1,
            overlapRatio: 0
        )
        let system = TrackTranscript(
            kind: .system,
            startOffsetSeconds: 0,
            durationSeconds: 3725,
            language: "en",
            segments: [
                TranscriptSegment(
                    id: "system-0",
                    startTime: 1.5,
                    endTime: 3.0,
                    text: "Hello team.",
                    confidence: 0.95,
                    words: [systemWord],
                    warnings: [],
                    speaker: "spk_0",
                    speakerConfidence: 1,
                    overlapRatio: 0
                ),
            ],
            warnings: [],
            cached: false,
            metadata: metadata
        )
        let mic = TrackTranscript(
            kind: .mic,
            startOffsetSeconds: 0,
            durationSeconds: 3725,
            language: "en",
            segments: [
                TranscriptSegment(
                    id: "mic-0",
                    startTime: 4.0,
                    endTime: 5.0,
                    text: "Hi, thanks.",
                    confidence: 0.95,
                    words: [micWord],
                    warnings: [],
                    speaker: "me",
                    speakerConfidence: 1,
                    overlapRatio: 0
                ),
            ],
            warnings: [],
            cached: false,
            metadata: metadata
        )
        return Transcript(
            meetingID: meeting.id,
            meetingTitle: meeting.title,
            generatedAt: meeting.updatedAt,
            tracks: [mic, system],
            metrics: TranscriptMetrics(
                modelLoadSeconds: 1,
                audioDurationSeconds: 3725,
                processingSeconds: 30,
                wallTimeSeconds: 31,
                realTimeFactor: 0.008,
                peakMemoryBytes: 2_000_000,
                cacheHits: 0,
                cacheMisses: 1
            )
        )
    }

    private static let metadata = ASRMetadata(
        engine: "parakeet-tdt-0.6b-v3",
        modelVersion: "v3",
        modelPath: "/tmp/models",
        sampleRate: 16_000,
        language: "en",
        languageSource: "NaturalLanguage",
        chunkCount: 1
    )
}
