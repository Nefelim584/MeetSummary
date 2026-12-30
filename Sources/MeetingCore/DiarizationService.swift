import FluidAudio
import Foundation

public struct DiarizationOptions: Sendable, Equatable {
    public var diarizeMic: Bool
    public var oneToOne: Bool

    public init(diarizeMic: Bool = false, oneToOne: Bool = false) {
        self.diarizeMic = diarizeMic
        self.oneToOne = oneToOne
    }
}

public struct DiarizationOutcome: Sendable {
    public var transcript: Transcript
    public var registry: SpeakerRegistry
    public var stats: [SpeakerStats]
    public var modelLoadSeconds: TimeInterval
    public var processingSeconds: TimeInterval

    public init(
        transcript: Transcript,
        registry: SpeakerRegistry,
        stats: [SpeakerStats],
        modelLoadSeconds: TimeInterval,
        processingSeconds: TimeInterval
    ) {
        self.transcript = transcript
        self.registry = registry
        self.stats = stats
        self.modelLoadSeconds = modelLoadSeconds
        self.processingSeconds = processingSeconds
    }
}

public struct DiarizationDependencies: Sendable {
    public var makeEngine: @Sendable () async throws -> any DiarizationEngine
    public var convertAudio: @Sendable (URL) throws -> [Float]
    public var modelDirectory: URL

    public init(
        makeEngine: @escaping @Sendable () async throws -> any DiarizationEngine,
        convertAudio: @escaping @Sendable (URL) throws -> [Float],
        modelDirectory: URL
    ) {
        self.makeEngine = makeEngine
        self.convertAudio = convertAudio
        self.modelDirectory = modelDirectory
    }

    public static func live(paths: Paths) -> DiarizationDependencies {
        DiarizationDependencies(
            makeEngine: {
                FluidOfflineDiarizerEngine(modelDirectory: paths.models)
            },
            convertAudio: { url in
                try AudioConverter().resampleAudioFile(url)
            },
            modelDirectory: paths.models
        )
    }
}

public enum DiarizationServiceError: Error, LocalizedError, Sendable {
    case conflictingOptions
    case trackMissing(TrackKind)
    case audioMissing(String)
    case invalidAudio(String)
    case engineUnavailable
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .conflictingOptions:
            return "--one-to-one and --diarize-mic cannot be used together."
        case .trackMissing(let kind):
            return "The meeting has no \(kind.displayName.lowercased()) track."
        case .audioMissing(let path):
            return "Audio file is missing: \(path)"
        case .invalidAudio(let message):
            return "Could not read audio for diarization: \(message)"
        case .engineUnavailable:
            return "Diarization engine is unavailable."
        case .writeFailed(let message):
            return "Could not write diarization results: \(message)"
        }
    }
}

public actor DiarizationService {
    private let dependencies: DiarizationDependencies
    private var engine: (any DiarizationEngine)?

    var hasLoadedEngine: Bool {
        engine != nil
    }

    public init(paths: Paths) {
        self.dependencies = .live(paths: paths)
    }

    init(dependencies: DiarizationDependencies) {
        self.dependencies = dependencies
    }

    public func diarize(
        meeting: MeetingMetadata,
        transcript: Transcript,
        options: DiarizationOptions,
        preloadedAudio: [TrackKind: [Float]] = [:],
        progress: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> DiarizationOutcome {
        if options.oneToOne && options.diarizeMic {
            throw DiarizationServiceError.conflictingOptions
        }

        let directory = URL(fileURLWithPath: meeting.directory, isDirectory: true)
        let micTrack = transcript.track(.mic)
        let systemTrack = transcript.track(.system)
        let micHasWords = micTrack.map(hasWords) ?? false
        let systemHasWords = systemTrack.map(hasWords) ?? false
        let needsDiarization = !options.oneToOne
            && (systemHasWords || (options.diarizeMic && micHasWords))

        var modelLoadSeconds: TimeInterval = 0
        var processingSeconds: TimeInterval = 0
        var diarizationEngine: (any DiarizationEngine)?

        do {
            try Task.checkCancellation()
            if needsDiarization {
                let start = Date()
                let newEngine = try await dependencies.makeEngine()
                do {
                    try await newEngine.loadModels(progress: progress)
                } catch {
                    await newEngine.unload()
                    throw error
                }
                engine = newEngine
                diarizationEngine = newEngine
                modelLoadSeconds = Date().timeIntervalSince(start)
            }

            var updatedTracks: [TrackTranscript] = []
            var newSpeakers: [SpeakerInfo] = []

            for track in transcript.tracks {
                try Task.checkCancellation()
                let wordsExist = hasWords(track)
                switch track.kind {
                case .mic:
                    if options.diarizeMic && !options.oneToOne, wordsExist {
                        let result = try await diarizeTrack(
                            track,
                            meeting: meeting,
                            engine: diarizationEngine,
                            preloadedAudio: preloadedAudio,
                            prefix: "mic_spk_",
                            fallbackSpeaker: "mic_spk_0",
                            progress: progress
                        )
                        updatedTracks.append(result.transcript)
                        newSpeakers.append(contentsOf: result.speakers)
                        processingSeconds += result.processingSeconds
                    } else {
                        let fixed = SpeakerAssigner.labelFixed(track, speaker: "me")
                        updatedTracks.append(fixed)
                        if wordsExist {
                            newSpeakers.append(
                                fixedSpeaker(
                                    "me",
                                    track: .mic,
                                    firstSeen: firstWordStart(fixed)
                                )
                            )
                        }
                    }
                case .system:
                    if options.oneToOne || !wordsExist {
                        let fixed = SpeakerAssigner.labelFixed(track, speaker: "them")
                        updatedTracks.append(fixed)
                        if wordsExist {
                            newSpeakers.append(
                                fixedSpeaker(
                                    "them",
                                    track: .system,
                                    firstSeen: firstWordStart(fixed)
                                )
                            )
                        }
                    } else {
                        let result = try await diarizeTrack(
                            track,
                            meeting: meeting,
                            engine: diarizationEngine,
                            preloadedAudio: preloadedAudio,
                            prefix: "spk_",
                            fallbackSpeaker: "spk_0",
                            progress: progress
                        )
                        updatedTracks.append(result.transcript)
                        newSpeakers.append(contentsOf: result.speakers)
                        processingSeconds += result.processingSeconds
                    }
                }
            }

            try Task.checkCancellation()

            var updated = transcript
            updated.schemaVersion = Transcript.currentSchemaVersion
            updated.generatedAt = Date()
            updated.tracks = updatedTracks
            updated.speakerStats = SpeakerStatsBuilder.stats(from: updated)

            // Recompute top-level warnings cleanly from updated tracks + echo detection so
            // re-diarization never leaves stale or duplicated warnings behind.
            var combinedWarnings = updatedTracks.flatMap(\.warnings)
            let mic = updated.track(.mic)
            let system = updated.track(.system)
            if EchoDetector.suspectsEcho(mic: mic, system: system) {
                combinedWarnings.append(
                    TranscriptWarning(
                        kind: .echoSuspected,
                        message: "microphone track appears to contain duplicated system audio"
                    )
                )
            }
            updated.warnings = combinedWarnings

            let uniqueSpeakers = deduplicate(newSpeakers)
            let existing = SpeakerStore.loadIfPresent(from: directory)
            let registry = SpeakerStore.merged(
                existing: existing,
                meetingID: meeting.id,
                newSpeakers: uniqueSpeakers
            )

            do {
                try TranscriptStore.write(updated, to: directory)
                try SpeakerStore.write(registry, to: directory)
            } catch {
                throw DiarizationServiceError.writeFailed(error.localizedDescription)
            }

            await unloadResources()

            return DiarizationOutcome(
                transcript: updated,
                registry: registry,
                stats: updated.speakerStats ?? [],
                modelLoadSeconds: modelLoadSeconds,
                processingSeconds: processingSeconds
            )
        } catch {
            await unloadResources()
            throw error
        }
    }

    private func unloadResources() async {
        if let engine {
            await engine.unload()
        }
        engine = nil
    }

    private func diarizeTrack(
        _ track: TrackTranscript,
        meeting: MeetingMetadata,
        engine: (any DiarizationEngine)?,
        preloadedAudio: [TrackKind: [Float]],
        prefix: String,
        fallbackSpeaker: String,
        progress: @escaping @Sendable (String) -> Void
    ) async throws -> (transcript: TrackTranscript, speakers: [SpeakerInfo], processingSeconds: TimeInterval) {
        guard let engine else {
            throw DiarizationServiceError.engineUnavailable
        }
        guard let meetingTrack = meeting.track(track.kind) else {
            throw DiarizationServiceError.trackMissing(track.kind)
        }

        progress("Diarizing \(track.kind.displayName)...")
        var samples: [Float]
        if let cached = preloadedAudio[track.kind], !cached.isEmpty {
            // Reuse 16 kHz mono samples decoded (and for `.mic`, echo-cancelled) during ASR
            // instead of decoding and resampling the entire WAV a second time.
            samples = cached
        } else {
            let audioURL = URL(fileURLWithPath: meeting.directory, isDirectory: true)
                .appendingPathComponent(meetingTrack.fileName)
            guard FileManager.default.fileExists(atPath: audioURL.path) else {
                throw DiarizationServiceError.audioMissing(audioURL.path)
            }
            do {
                samples = try dependencies.convertAudio(audioURL)
            } catch {
                throw DiarizationServiceError.invalidAudio(error.localizedDescription)
            }
            guard !samples.isEmpty else {
                throw DiarizationServiceError.invalidAudio("empty audio track")
            }

            if track.kind == .mic, let systemTrack = meeting.track(.system) {
                let refSamples: [Float]?
                if let cachedSystem = preloadedAudio[.system], !cachedSystem.isEmpty {
                    refSamples = cachedSystem
                } else {
                    let systemURL = URL(fileURLWithPath: meeting.directory, isDirectory: true)
                        .appendingPathComponent(systemTrack.fileName)
                    refSamples = FileManager.default.fileExists(atPath: systemURL.path)
                        ? (try? dependencies.convertAudio(systemURL))
                        : nil
                }
                if let refSamples, !refSamples.isEmpty {
                    let aec = AcousticEchoCanceller.cancelEcho(
                        mic: samples,
                        reference: refSamples,
                        micOffsetSeconds: meetingTrack.startOffsetSeconds,
                        referenceOffsetSeconds: systemTrack.startOffsetSeconds,
                        sampleRate: Double(ASRModelInfo.sampleRate)
                    )
                    samples = aec.samples
                }
            }
        }

        let output = try await engine.diarize(samples: samples)
        let normalized = DiarizationTurnNormalizer.normalize(
            output.turns,
            duration: track.durationSeconds
        )
        let (turns, speakers) = SpeakerIDMapper.canonicalize(
            normalized,
            prefix: prefix,
            track: track.kind,
            startOffset: track.startOffsetSeconds
        )

        if turns.isEmpty {
            var assigned = SpeakerAssigner.assign(
                track,
                turns: [],
                fallbackSpeaker: fallbackSpeaker
            )
            assigned.warnings.append(
                TranscriptWarning(
                    kind: .speakerUncertain,
                    message: "diarization returned no speaker turns"
                )
            )
            let info = fixedSpeaker(
                fallbackSpeaker,
                track: track.kind,
                firstSeen: firstWordStart(assigned)
            )
            return (assigned, [info], output.processingTime)
        }

        let assigned = SpeakerAssigner.assign(
            track,
            turns: turns,
            fallbackSpeaker: fallbackSpeaker
        )
        return (assigned, speakers, output.processingTime)
    }

    private func fixedSpeaker(
        _ id: String,
        track: TrackKind,
        firstSeen: TimeInterval?
    ) -> SpeakerInfo {
        let index = id == "me" ? 0 : 1
        return SpeakerInfo(
            id: id,
            displayName: SpeakerStore.defaultDisplayName(for: id),
            color: SpeakerStore.color(forIndex: index),
            track: track,
            firstSeen: firstSeen
        )
    }

    private func deduplicate(_ speakers: [SpeakerInfo]) -> [SpeakerInfo] {
        var byID: [String: SpeakerInfo] = [:]
        for speaker in speakers {
            if var existing = byID[speaker.id] {
                if let first = speaker.firstSeen {
                    existing.firstSeen = min(existing.firstSeen ?? first, first)
                }
                byID[speaker.id] = existing
            } else {
                byID[speaker.id] = speaker
            }
        }
        return byID.values.sorted {
            let left = $0.firstSeen ?? .infinity
            let right = $1.firstSeen ?? .infinity
            if left != right { return left < right }
            return $0.id < $1.id
        }
    }

    private func hasWords(_ track: TrackTranscript) -> Bool {
        track.segments.contains { !$0.words.isEmpty }
    }

    private func firstWordStart(_ track: TrackTranscript) -> TimeInterval? {
        track.segments.first(where: { !$0.words.isEmpty })?.words.first?.startTime
    }
}
