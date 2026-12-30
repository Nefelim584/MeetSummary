import FluidAudio
import Foundation

public struct TranscriptionResult: Sendable {
    public let transcript: Transcript
    public let transcriptURL: URL
    /// Optional 16 kHz mono PCM retained for immediate downstream diarization so the WAV
    /// is not decoded and resampled twice. Empty unless requested via `retainAudioTracks`.
    public let retainedAudio: [TrackKind: [Float]]

    public init(
        transcript: Transcript,
        transcriptURL: URL,
        retainedAudio: [TrackKind: [Float]] = [:]
    ) {
        self.transcript = transcript
        self.transcriptURL = transcriptURL
        self.retainedAudio = retainedAudio
    }
}

public struct TranscriptionDependencies: Sendable {
    public var makeEngine: @Sendable () async throws -> any ASREngine
    public var makeSegmenter: @Sendable () async throws -> any SpeechSegmenting
    public var convertAudio: @Sendable (URL) throws -> [Float]
    public var cacheDirectory: URL
    public var modelDirectory: URL

    public init(
        makeEngine: @escaping @Sendable () async throws -> any ASREngine,
        makeSegmenter: @escaping @Sendable () async throws -> any SpeechSegmenting,
        convertAudio: @escaping @Sendable (URL) throws -> [Float],
        cacheDirectory: URL,
        modelDirectory: URL
    ) {
        self.makeEngine = makeEngine
        self.makeSegmenter = makeSegmenter
        self.convertAudio = convertAudio
        self.cacheDirectory = cacheDirectory
        self.modelDirectory = modelDirectory
    }

    public static func live(paths: Paths) -> TranscriptionDependencies {
        let modelDirectory = paths.models.appendingPathComponent(
            ASRModelInfo.modelFolderName,
            isDirectory: true
        )
        let modelsDirectory = paths.models
        return TranscriptionDependencies(
            makeEngine: {
                ParakeetUltraEngine(modelDirectory: modelDirectory)
            },
            makeSegmenter: {
                let config = VadConfig.default
                let loaded = try await DownloadUtils.loadModels(
                    .vad,
                    modelNames: Array(ModelNames.VAD.requiredModels),
                    directory: modelsDirectory,
                    computeUnits: config.computeUnits
                )
                guard let vadModel = loaded[ModelNames.VAD.sileroVadFile] else {
                    throw SpeechSegmentationError.failed(
                        "Silero VAD model missing in \(paths.vadModelDirectory.path)"
                    )
                }
                let manager = VadManager(config: config, vadModel: vadModel)
                return FluidSpeechSegmenter(manager: manager)
            },
            convertAudio: { url in
                try AudioConverter().resampleAudioFile(url)
            },
            cacheDirectory: paths.appSupport.appendingPathComponent(
                "TranscriptionCache",
                isDirectory: true
            ),
            modelDirectory: modelDirectory
        )
    }
}

public enum TranscriptionError: Error, LocalizedError, Sendable {
    case noTracksSelected
    case trackMissing(TrackKind)
    case audioMissing(String)
    case invalidAudio(String)
    case speechSegmentationFailed(TrackKind, String)
    case allChunksFailed(TrackKind)
    case transcriptWriteFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noTracksSelected:
            return "Select at least one track to transcribe."
        case .trackMissing(let kind):
            return "The meeting has no \(kind.displayName.lowercased()) track."
        case .audioMissing(let path):
            return "Audio file is missing: \(path)"
        case .invalidAudio(let message):
            return "Could not read audio: \(message)"
        case .speechSegmentationFailed(let kind, let message):
            return "Speech segmentation failed for \(kind.displayName): \(message)"
        case .allChunksFailed(let kind):
            return "Every ASR chunk failed for \(kind.displayName)."
        case .transcriptWriteFailed(let message):
            return "Could not write transcript.json: \(message)"
        }
    }
}

public actor TranscriptionService {
    private let dependencies: TranscriptionDependencies
    private var engine: (any ASREngine)?
    private var segmenter: (any SpeechSegmenting)?

    var hasLoadedResources: Bool {
        engine != nil || segmenter != nil
    }

    public init(paths: Paths) {
        self.dependencies = .live(paths: paths)
    }

    init(dependencies: TranscriptionDependencies) {
        self.dependencies = dependencies
    }

    public func transcribe(
        meeting: MeetingMetadata,
        tracks requestedTracks: Set<TrackKind> = Set(TrackKind.allCases),
        force: Bool = false,
        retainAudioTracks: Set<TrackKind> = [],
        progress: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> TranscriptionResult {
        let wallStart = Date()
        guard !requestedTracks.isEmpty else {
            throw TranscriptionError.noTracksSelected
        }

        let meetingDirectory = URL(fileURLWithPath: meeting.directory, isDirectory: true)
        let transcriptURL = meetingDirectory.appendingPathComponent(TranscriptStore.fileName)
        let existing = try? TranscriptStore.load(from: meetingDirectory)

        var asrLoadSeconds: TimeInterval = 0
        var vadLoadSeconds: TimeInterval = 0
        var processingSeconds: TimeInterval = 0
        var cacheHits = 0
        var cacheMisses = 0
        var audioDuration: TimeInterval = 0
        var resultTracks: [TrackTranscript] = []
        var cachedSystemHash: String?
        var cachedSystemSamples: [Float]?
        var retainedAudio: [TrackKind: [Float]] = [:]

        do {
            for kind in [TrackKind.mic, .system] {
                try Task.checkCancellation()
                if requestedTracks.contains(kind) {
                    guard let track = meeting.track(kind) else {
                        throw TranscriptionError.trackMissing(kind)
                    }
                    let audioURL = meetingDirectory.appendingPathComponent(track.fileName)
                    guard FileManager.default.fileExists(atPath: audioURL.path) else {
                        throw TranscriptionError.audioMissing(audioURL.path)
                    }

                    audioDuration += track.durationSeconds
                    progress("\(kind.displayName): hashing audio")
                    let audioHash: String
                    if kind == .system, let existingHash = cachedSystemHash {
                        audioHash = existingHash
                    } else {
                        audioHash = try FileHasher.sha256Hex(of: audioURL)
                        if kind == .system {
                            cachedSystemHash = audioHash
                        }
                    }

                    var referenceContext: EchoReferenceContext?
                    if kind == .mic, let systemTrack = meeting.track(.system) {
                        let systemURL = meetingDirectory.appendingPathComponent(systemTrack.fileName)
                        if FileManager.default.fileExists(atPath: systemURL.path) {
                            let sysHash: String
                            if let existingHash = cachedSystemHash {
                                sysHash = existingHash
                            } else {
                                sysHash = try FileHasher.sha256Hex(of: systemURL)
                                cachedSystemHash = sysHash
                            }
                            referenceContext = EchoReferenceContext(
                                track: systemTrack,
                                url: systemURL,
                                audioHash: sysHash
                            )
                        }
                    }

                    let key = cacheKey(
                        audioHash: audioHash,
                        kind: kind,
                        track: track,
                        referenceHash: referenceContext?.audioHash,
                        referenceOffset: referenceContext?.track.startOffsetSeconds
                    )

                    if !force, let cached = loadCachedTrack(key: key, kind: kind) {
                        cacheHits += 1
                        progress("\(kind.displayName): cache hit")
                        resultTracks.append(cached)
                        continue
                    }

                    cacheMisses += 1
                    if engine == nil {
                        try Task.checkCancellation()
                        let start = Date()
                        progress("Loading Parakeet v3 ASR models...")
                        let newEngine = try await dependencies.makeEngine()
                        do {
                            try await newEngine.loadModels(progress: progress)
                        } catch {
                            await newEngine.unload()
                            throw error
                        }
                        engine = newEngine
                        asrLoadSeconds += Date().timeIntervalSince(start)
                    }
                    if segmenter == nil {
                        try Task.checkCancellation()
                        let start = Date()
                        progress("Loading Silero VAD...")
                        segmenter = try await dependencies.makeSegmenter()
                        vadLoadSeconds += Date().timeIntervalSince(start)
                    }
                    guard let engine, let segmenter else {
                        throw TranscriptionError.speechSegmentationFailed(
                            kind,
                            "speech engines are unavailable"
                        )
                    }

                    let preloadedSamples: [Float]? = kind == .system ? cachedSystemSamples : nil
                    let referenceSamples: [Float]?
                    if let referenceContext {
                        if let existingSamples = cachedSystemSamples {
                            referenceSamples = existingSamples
                        } else {
                            do {
                                let decoded = try dependencies.convertAudio(referenceContext.url)
                                cachedSystemSamples = decoded
                                referenceSamples = decoded
                            } catch {
                                Log.warn(
                                    .asr,
                                    "skipping mic AEC: could not read system audio: \(error.localizedDescription)"
                                )
                                referenceSamples = nil
                            }
                        }
                    } else {
                        referenceSamples = nil
                    }

                    let trackResult = try await transcribeTrack(
                        kind: kind,
                        track: track,
                        audioURL: audioURL,
                        preloadedSamples: preloadedSamples,
                        referenceSamples: referenceSamples,
                        referenceOffsetSeconds: referenceContext?.track.startOffsetSeconds,
                        retainProcessedSamples: retainAudioTracks.contains(kind),
                        cacheKey: key,
                        engine: engine,
                        segmenter: segmenter,
                        progress: progress
                    )
                    processingSeconds += trackResult.processingSeconds
                    resultTracks.append(trackResult.transcript)
                    if let kept = trackResult.processedSamples {
                        retainedAudio[kind] = kept
                    }
                    // Release cached system PCM as soon as it is no longer needed for `.system` ASR.
                    if kind == .system || !requestedTracks.contains(.system) {
                        if retainAudioTracks.contains(.system), let cachedSystemSamples, retainedAudio[.system] == nil {
                            retainedAudio[.system] = cachedSystemSamples
                        }
                        cachedSystemSamples = nil
                    }
                } else if let preserved = existing?.track(kind) {
                    resultTracks.append(preserved)
                }
            }

            try Task.checkCancellation()

            let peakMemory = MemoryProbe.peakFootprintBytes()
            let wallTime = Date().timeIntervalSince(wallStart)
            let metrics = TranscriptMetrics(
                modelLoadSeconds: asrLoadSeconds + vadLoadSeconds,
                audioDurationSeconds: audioDuration,
                processingSeconds: processingSeconds,
                wallTimeSeconds: wallTime,
                realTimeFactor: audioDuration > 0 ? processingSeconds / audioDuration : 0,
                peakMemoryBytes: peakMemory,
                cacheHits: cacheHits,
                cacheMisses: cacheMisses
            )

            let transcript = Transcript(
                meetingID: meeting.id,
                meetingTitle: meeting.title,
                generatedAt: Date(),
                tracks: resultTracks,
                metrics: metrics,
                warnings: resultTracks.flatMap(\.warnings)
            )

            do {
                try TranscriptStore.write(transcript, to: meetingDirectory)
            } catch {
                throw TranscriptionError.transcriptWriteFailed(error.localizedDescription)
            }
            progress("Transcript written to \(transcriptURL.path)")

            await unloadResources()
            return TranscriptionResult(
                transcript: transcript,
                transcriptURL: transcriptURL,
                retainedAudio: retainedAudio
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
        segmenter = nil
    }

    private func transcribeTrack(
        kind: TrackKind,
        track: AudioTrackMetadata,
        audioURL: URL,
        preloadedSamples: [Float]?,
        referenceSamples: [Float]?,
        referenceOffsetSeconds: TimeInterval?,
        retainProcessedSamples: Bool,
        cacheKey: String,
        engine: any ASREngine,
        segmenter: any SpeechSegmenting,
        progress: @escaping @Sendable (String) -> Void
    ) async throws -> TrackTranscription {
        var samples: [Float]
        if let preloadedSamples {
            samples = preloadedSamples
        } else {
            progress("\(kind.displayName): converting to 16 kHz mono")
            do {
                samples = try dependencies.convertAudio(audioURL)
            } catch {
                throw TranscriptionError.invalidAudio(error.localizedDescription)
            }
        }
        guard !samples.isEmpty else {
            throw TranscriptionError.invalidAudio("empty audio track")
        }

        if kind == .mic, let referenceSamples, !referenceSamples.isEmpty {
            progress("\(kind.displayName): cancelling system echo")
            let aec = AcousticEchoCanceller.cancelEcho(
                mic: samples,
                reference: referenceSamples,
                micOffsetSeconds: track.startOffsetSeconds,
                referenceOffsetSeconds: referenceOffsetSeconds ?? 0,
                sampleRate: Double(ASRModelInfo.sampleRate)
            )
            if aec.echoDetected {
                Log.info(
                    .asr,
                    String(
                        format: "mic AEC applied: delay=%.1fms psr=%.1f erle=%.1fdB",
                        aec.estimatedDelaySeconds * 1000,
                        aec.couplingPSR,
                        aec.erleDB
                    )
                )
            }
            samples = aec.samples
        }

        let duration = Double(samples.count) / Double(ASRModelInfo.sampleRate)
        var trackWarnings: [TranscriptWarning] = []

        let clipped = AudioInspector.clippedSampleCount(samples)
        if clipped > max(16, samples.count / 10_000) {
            trackWarnings.append(
                TranscriptWarning(
                    kind: .clippedAudio,
                    message: "\(clipped) clipped samples detected"
                )
            )
        }

        try Task.checkCancellation()
        progress("\(kind.displayName): segmenting speech")
        let rawSegments: [SpeechSegment]
        do {
            rawSegments = try await segmenter.segments(
                in: samples,
                config: .meeting
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw TranscriptionError.speechSegmentationFailed(
                kind,
                error.localizedDescription
            )
        }
        let speechSegments = ChunkBuilder.chunks(
            from: rawSegments,
            maxDuration: SpeechSegmentationConfig.meeting.maxSpeechDuration
        )

        var words: [RawWord] = []
        var processingSeconds: TimeInterval = 0
        var chunkFailures = 0
        let chunkCount = speechSegments.count

        if speechSegments.isEmpty {
            trackWarnings.append(
                TranscriptWarning(kind: .noSpeech, message: "no speech detected")
            )
        } else {
            progress("\(kind.displayName): \(chunkCount) speech chunks")
        }

        for (index, segment) in speechSegments.enumerated() {
            try Task.checkCancellation()
            progress("\(kind.displayName): chunk \(index + 1)/\(chunkCount)")
            let startSample = max(
                0,
                min(samples.count, Int((segment.startTime * Double(ASRModelInfo.sampleRate)).rounded()))
            )
            let endSample = max(
                startSample,
                min(samples.count, Int((segment.endTime * Double(ASRModelInfo.sampleRate)).rounded()))
            )
            guard endSample > startSample else { continue }

            var chunk = Array(samples[startSample..<endSample])
            if chunk.count < ASRModelInfo.sampleRate {
                chunk.append(
                    contentsOf: repeatElement(0, count: ASRModelInfo.sampleRate - chunk.count)
                )
            }
            let chunkStart = Double(startSample) / Double(ASRModelInfo.sampleRate)

            do {
                let result = try await engine.transcribe(samples: chunk, source: kind)
                processingSeconds += result.processingTime
                let chunkWords = WordBuilder.words(
                    from: result.tokens,
                    chunkStart: chunkStart,
                    timeOffset: track.startOffsetSeconds
                )
                let trimmedText = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if chunkWords.isEmpty, !trimmedText.isEmpty {
                    let fallbackStart = chunkStart + track.startOffsetSeconds
                    let fallbackEnd = max(fallbackStart, segment.endTime + track.startOffsetSeconds)
                    words.append(
                        RawWord(
                            text: trimmedText,
                            startTime: fallbackStart,
                            endTime: fallbackEnd,
                            confidence: result.confidence
                        )
                    )
                    trackWarnings.append(
                        TranscriptWarning(
                            kind: .missingTimestamps,
                            message: "chunk \(index + 1) had no token timings"
                        )
                    )
                } else {
                    words.append(contentsOf: chunkWords)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                chunkFailures += 1
                trackWarnings.append(
                    TranscriptWarning(
                        kind: .chunkFailed,
                        message: "chunk \(index + 1) failed: \(error.localizedDescription)"
                    )
                )
            }
        }

        if chunkFailures == chunkCount, chunkCount > 0 {
            throw TranscriptionError.allChunksFailed(kind)
        }

        let (deduped, removed) = WordMerger.deduplicate(words)
        if removed > 0 {
            trackWarnings.append(
                TranscriptWarning(
                    kind: .duplicateBoundary,
                    message: "removed \(removed) duplicated overlap words"
                )
            )
        }

        let segments = SegmentBuilder.segments(from: deduped, kind: kind)
        let text = segments.map(\.text).joined(separator: " ")
        if segments.isEmpty, !speechSegments.isEmpty, chunkFailures == 0 {
            trackWarnings.append(
                TranscriptWarning(kind: .emptyTranscript, message: "no words transcribed")
            )
        }
        if looksRepetitive(text) {
            trackWarnings.append(
                TranscriptWarning(
                    kind: .suspectedHallucination,
                    message: "repeated short phrase detected"
                )
            )
        }

        let language = LanguageDetector.detect(text)
        if language == nil, !text.isEmpty {
            trackWarnings.append(
                TranscriptWarning(kind: .languageUnknown, message: "could not detect language")
            )
        }

        let metadata = ASRMetadata(
            engine: ASRModelInfo.engineName,
            modelVersion: ASRModelInfo.modelVersion,
            modelPath: dependencies.modelDirectory.path,
            sampleRate: ASRModelInfo.sampleRate,
            language: language,
            languageSource: "NaturalLanguage",
            chunkCount: chunkCount
        )
        let transcript = TrackTranscript(
            kind: kind,
            startOffsetSeconds: track.startOffsetSeconds,
            durationSeconds: duration,
            language: language,
            segments: segments,
            warnings: trackWarnings,
            cached: false,
            metadata: metadata
        )
        writeCache(transcript, key: cacheKey)
        return TrackTranscription(
            transcript: transcript,
            processingSeconds: processingSeconds,
            processedSamples: retainProcessedSamples ? samples : nil
        )
    }

    private func cacheKey(
        audioHash: String,
        kind: TrackKind,
        track: AudioTrackMetadata,
        referenceHash: String?,
        referenceOffset: TimeInterval?
    ) -> String {
        var components = [
            ASRModelInfo.engineName,
            ASRModelInfo.modelVersion,
            dependencies.modelDirectory.path,
            SpeechSegmentationConfig.meeting.cacheKey,
            kind.rawValue,
            String(format: "%.6f", track.startOffsetSeconds),
            "transcript-v1",
        ]
        if let referenceHash {
            components.append("aec-v1")
            components.append(referenceHash)
            components.append(String(format: "%.6f", referenceOffset ?? 0))
        }
        let config = components.joined(separator: "|")
        return Hashing.sha256Hex("\(audioHash)|\(config)")
    }

    private func cacheURL(for key: String) -> URL {
        dependencies.cacheDirectory.appendingPathComponent("\(key).json")
    }

    private func loadCachedTrack(key: String, kind: TrackKind) -> TrackTranscript? {
        guard let data = try? Data(contentsOf: cacheURL(for: key)) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard
            var track = try? decoder.decode(TrackTranscript.self, from: data),
            track.kind == kind
        else {
            return nil
        }
        track.cached = true
        return track
    }

    private func writeCache(_ track: TrackTranscript, key: String) {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(
                at: dependencies.cacheDirectory,
                withIntermediateDirectories: true
            )
            var stored = track
            stored.cached = false
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(stored)
            try data.write(to: cacheURL(for: key), options: .atomic)
        } catch {
            Log.warn(.asr, "could not write transcript cache: \(error.localizedDescription)")
        }
    }

    private func looksRepetitive(_ text: String) -> Bool {
        let words = text.lowercased().split(whereSeparator: { $0.isWhitespace })
        guard words.count >= 6 else { return false }
        let unique = Set(words)
        return Double(unique.count) / Double(words.count) < 0.2
    }
}

private struct TrackTranscription {
    let transcript: TrackTranscript
    let processingSeconds: TimeInterval
    let processedSamples: [Float]?
}

private struct EchoReferenceContext {
    let track: AudioTrackMetadata
    let url: URL
    let audioHash: String
}
