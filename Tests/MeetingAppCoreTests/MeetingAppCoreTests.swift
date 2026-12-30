import Foundation
import MeetingAppCore
import MeetingCore
import Testing

@Suite("MeetingAppCore state models")
@MainActor
struct MeetingAppCoreTests {
    // MARK: - ProcessingQueue

    @Test func processingQueueDeduplicatesAndRunsSequentiallyRetainingCompleteProgress() async {
        let queue = ProcessingQueue()
        var started: [UUID] = []
        let first = UUID()
        let second = UUID()

        queue.configure { id in
            started.append(id)
            queue.update(stage: "Transcribing", progress: 0.4)
            try await Task.sleep(for: .milliseconds(20))
            queue.update(stage: "Summarizing", progress: 0.85)
        }

        queue.enqueue(first)
        queue.enqueue(first)   // duplicate of active job -> ignored
        queue.enqueue(second)
        queue.enqueue(second)  // duplicate of pending job -> ignored
        #expect(queue.isRunning)
        #expect(queue.currentMeetingID == first)
        #expect(queue.pendingCount == 1)

        await waitUntil { !queue.isRunning && started.count == 2 }

        #expect(started == [first, second])
        #expect(queue.stage == "Complete")
        #expect(queue.progress == 1.0)
        #expect(queue.pendingCount == 0)
        #expect(queue.currentMeetingID == nil)
        #expect(queue.errorMessage == nil)
    }

    @Test func processingQueueRecordsFailureAndRetriesLastFailedMeeting() async {
        enum SampleError: LocalizedError {
            case failedOnce
            var errorDescription: String? { "temporary failure" }
        }

        let queue = ProcessingQueue()
        let id = UUID()
        var attempts = 0

        queue.configure { _ in
            attempts += 1
            if attempts == 1 {
                throw SampleError.failedOnce
            }
            queue.update(stage: "Done", progress: 0.9)
        }

        queue.enqueue(id)
        await waitUntil { !queue.isRunning && attempts == 1 }

        #expect(queue.stage == "Failed")
        #expect(queue.progress == 0)
        #expect(queue.errorMessage == "temporary failure")
        #expect(queue.lastFailedMeetingID == id)

        queue.retryLastFailure()
        await waitUntil { !queue.isRunning && attempts == 2 }

        #expect(attempts == 2)
        #expect(queue.stage == "Complete")
        #expect(queue.progress == 1.0)
        #expect(queue.errorMessage == nil)

        queue.clearError()
        #expect(queue.errorMessage == nil)
    }

    @Test func processingQueueCancelPreventsFinishingWorkerRaceAndClearsPending() async {
        let queue = ProcessingQueue()
        let first = UUID()
        let second = UUID()
        var ranSecond = false

        queue.configure { id in
            if id == second {
                ranSecond = true
                return
            }
            // Deliberately ignore Task cancellation briefly and return normally to verify
            // the generation guard prevents the stale completion from overwriting "Cancelled".
            try? await Task.sleep(for: .milliseconds(40))
        }

        queue.enqueue(first)
        queue.enqueue(second)
        #expect(queue.pendingCount == 1)

        try? await Task.sleep(for: .milliseconds(5))
        queue.cancel()

        #expect(!queue.isRunning)
        #expect(queue.stage == "Cancelled")
        #expect(queue.progress == 0)
        #expect(queue.pendingCount == 0)
        #expect(queue.currentMeetingID == nil)

        // Wait past the old worker's sleep to verify it does not overwrite Cancelled -> Complete.
        try? await Task.sleep(for: .milliseconds(70))
        #expect(!queue.isRunning)
        #expect(queue.stage == "Cancelled")
        #expect(queue.progress == 0)
        #expect(!ranSecond)
    }

    // MARK: - MeetingDetailModel

    @Test func meetingDetailModelLoadsSearchesWithMicFallbackAndRenamesSpeakers() async throws {
        let fixture = try DetailFixture()
        defer { fixture.cleanup() }

        let model = MeetingDetailModel()
        let record = try #require(try fixture.library.meeting(id: fixture.meeting.id))

        await model.load(record: record, paths: fixture.paths, library: fixture.library)
        #expect(!model.isLoading)
        #expect(model.errorMessage == nil)
        #expect(model.metadata?.id == fixture.meeting.id)
        #expect(model.filteredSegments.count == 2)

        // Undiarized mic segment has speaker == nil; fallback must resolve to "me" -> "Me",
        // NOT "them". Searching for "Me" must match only the mic segment.
        model.searchText = "Me"
        #expect(model.filteredSegments.count == 1)
        #expect(model.filteredSegments[0].track == .mic)

        // Search by text content.
        model.searchText = "roadmap"
        #expect(model.filteredSegments.count == 1)
        #expect(model.filteredSegments[0].track == .system)

        // Blank speaker name is rejected without mutating registry.
        let rejected = await model.saveSpeakerName(speakerID: "spk_0", name: "   ")
        #expect(!rejected)

        // Valid speaker rename persists to speakers.json, refreshes library, and matches search.
        let renamed = await model.saveSpeakerName(speakerID: "spk_0", name: "Elena")
        #expect(renamed)
        #expect(model.displayName(for: "spk_0") == "Elena")

        model.searchText = "elena"
        #expect(model.filteredSegments.count == 1)
        #expect(model.filteredSegments[0].track == .system)

        let refreshed = try #require(try fixture.library.meeting(id: fixture.meeting.id))
        #expect(refreshed.participants.contains("Elena"))
    }

    // MARK: - AppSettings

    @Test func appSettingsRoundTripsUserDefaultsAndClampsLLMConfig() {
        let suiteName = "com.nefelim584.MeetSummary.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let baseLLM = LLMConfig(
            executable: URL(fileURLWithPath: "/usr/local/bin/llm"),
            preset: "-Q4u",
            host: "127.0.0.1",
            port: 8_090,
            contextSize: 16_384,
            gpuLayers: 32,
            threads: 8,
            modelPath: URL(fileURLWithPath: "/tmp/model.gguf")
        )

        defaults.set(false, forKey: "settings.deleteAudioAfterTranscription")
        let settings = AppSettings(
            defaults: defaults,
            baseLLM: baseLLM,
            defaultVaultPath: "/tmp/default-vault"
        )
        #expect(settings.vaultPath == "/tmp/default-vault")
        #expect(settings.audioRetention == .ephemeral)
        #expect(settings.llmPort == 8_090)
        #expect(settings.llmContext == 16_384)
        #expect(settings.autoStartLLM)
        #expect(!settings.liveCaptionsEnabled)

        settings.vaultPath = "/tmp/custom-vault"
        settings.llmPort = 9_100
        settings.llmContext = 8_192
        settings.autoStartLLM = false
        settings.deleteAudioAfterExport = true
        settings.audioRetention = .ttl(hours: 24)
        settings.notionParentPageID = "page-123"
        settings.notionCloudExportEnabled = true
        settings.liveCaptionsEnabled = true
        settings.hasCompletedOnboarding = true

        // Rehydrate from the same UserDefaults suite.
        let reloaded = AppSettings(
            defaults: defaults,
            baseLLM: baseLLM,
            defaultVaultPath: "/tmp/default-vault"
        )
        #expect(reloaded.vaultPath == "/tmp/custom-vault")
        #expect(reloaded.llmPort == 9_100)
        #expect(reloaded.llmContext == 8_192)
        #expect(!reloaded.autoStartLLM)
        #expect(reloaded.deleteAudioAfterExport)
        #expect(reloaded.audioRetention == .ttl(hours: 24))
        #expect(reloaded.notionParentPageID == "page-123")
        #expect(reloaded.notionCloudExportEnabled)
        #expect(reloaded.liveCaptionsEnabled)
        #expect(reloaded.hasCompletedOnboarding)

        // Apply out-of-range snapshot values -> clamped by validated() and llmConfig(base:).
        let invalidSnapshot = AppSettingsSnapshot(
            vaultPath: "/tmp/applied-vault",
            llmPort: 0,
            llmContext: 512,
            autoStartLLM: true,
            deleteAudioAfterExport: false,
            audioRetention: .keep,
            asrEngine: "",
            languageHint: "",
            liveCaptionsEnabled: false,
            notionParentPageID: "",
            notionCloudExportEnabled: false
        )
        reloaded.apply(invalidSnapshot)
        #expect(reloaded.vaultPath == "/tmp/applied-vault")
        #expect(reloaded.llmPort >= 1_024)
        #expect(reloaded.llmContext >= 2_048)

        reloaded.llmPort = 99_999
        reloaded.llmContext = 100
        let clampedLLM = reloaded.llmConfig(base: baseLLM)
        #expect(clampedLLM.port == 65_535)
        #expect(clampedLLM.contextSize == 2_048)
    }

    @Test func providerPersistsLocallyButNeverEntersPortableSettingsOrDiagnostics() throws {
        let suite = "MeetSummary.ProviderTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let base = LLMConfig(executable: URL(fileURLWithPath: "/bin/echo"),
                             modelPath: URL(fileURLWithPath: "/tmp/test-model"))
        func settings() -> AppSettings {
            AppSettings(defaults: defaults, baseLLM: base, defaultVaultPath: "/tmp/vault")
        }
        let app = settings()
        #expect(app.provider.kind == .localManaged)
        let profile = LLMProviderProfile(
            kind: .openAICompatible, baseURL: "https://private-gpu.example/v1",
            modelID: "private-model", contextSize: 32768, authMode: .bearer
        )
        let credentials = LLMCredentials(apiKey: "test-secret", extraHeaders: ["X-Title": "private-header"])
        let config = try base.configured(profile: profile, credentials: credentials, allowRemote: true)
        try app.activateProvider(config.profile)

        let restored = settings()
        #expect(restored.provider == profile)
        #expect(restored.privacyDescription.contains("private-gpu.example"))
        var other = profile
        other.baseURL = "https://other.example/v1"
        #expect(other.credentialAccount != restored.provider.credentialAccount)
        other = profile
        other.authMode = .customHeader
        #expect(other.credentialAccount != restored.provider.credentialAccount)

        let report = DiagnosticsReport(
            macOSVersion: "15.0", architecture: "arm64", physicalMemoryBytes: 16_000_000_000,
            freeDiskBytes: nil, meetingCount: 0,
            modelPresence: .init(parakeet: true, diarization: true, vad: true),
            settings: restored.snapshot,
            paths: .init(appSupport: "/tmp", recordings: "/tmp", models: "/tmp", logs: "/tmp", vault: "/tmp")
        )
        let diagnosticJSON = String(decoding: try report.encoded(), as: UTF8.self)
        let portableJSON = String(decoding: try restored.snapshot.encoded(), as: UTF8.self)
        for text in [diagnosticJSON, portableJSON] {
            #expect(!text.contains("private-gpu.example"))
            #expect(!text.contains("private-model"))
            #expect(!text.contains("test-secret"))
            #expect(!text.contains("private-header"))
        }
        #expect(!String(reflecting: config).contains("test-secret"))
        try restored.activateProvider(LLMProviderProfile())
        let local = settings()
        #expect(local.provider.kind == .localManaged)
        #expect(local.savedProvider(.openAICompatible) == profile)
    }

    // MARK: - AudioPlaybackModel

    @Test func audioPlaybackModelResolvesPreferredTrackAndClearsStaleErrors() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryPlaybackTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let meeting = MeetingMetadata(
            id: UUID(),
            title: "Playback",
            createdAt: Date(),
            updatedAt: Date(),
            macOSVersion: "15.0",
            status: .finished,
            durationSeconds: 1.0,
            directory: dir.path,
            tracks: [
                AudioTrackMetadata(
                    kind: .mic,
                    fileName: "mic.wav",
                    sampleRate: 16_000,
                    channelCount: 1,
                    durationSeconds: 1.0,
                    firstHostTime: nil,
                    startOffsetSeconds: 0
                ),
                AudioTrackMetadata(
                    kind: .system,
                    fileName: "system.wav",
                    sampleRate: 16_000,
                    channelCount: 1,
                    durationSeconds: 1.0,
                    firstHostTime: nil,
                    startOffsetSeconds: 0
                ),
            ]
        )

        // No WAV files on disk yet -> errorMessage set.
        #expect(AudioPlaybackModel.resolveTrack(meeting: meeting, preferredTrack: .mic) == nil)
        let playback = AudioPlaybackModel()
        playback.play(meeting: meeting, track: .mic, at: 0)
        #expect(!playback.isPlaying)
        #expect(playback.errorMessage != nil)

        // Create both valid WAV files -> preferred track is honored.
        try writeSilentWAV(to: dir.appendingPathComponent("mic.wav"), durationSeconds: 0.5)
        try writeSilentWAV(to: dir.appendingPathComponent("system.wav"), durationSeconds: 0.5)

        let micChoice = try #require(
            AudioPlaybackModel.resolveTrack(meeting: meeting, preferredTrack: .mic)
        )
        #expect(micChoice.kind == .mic)
        #expect(micChoice.url.lastPathComponent == "mic.wav")

        let systemChoice = try #require(
            AudioPlaybackModel.resolveTrack(meeting: meeting, preferredTrack: .system)
        )
        #expect(systemChoice.kind == .system)
        #expect(systemChoice.url.lastPathComponent == "system.wav")

        // Removing mic.wav falls back to system.wav.
        try FileManager.default.removeItem(at: dir.appendingPathComponent("mic.wav"))
        let fallbackChoice = try #require(
            AudioPlaybackModel.resolveTrack(meeting: meeting, preferredTrack: .mic)
        )
        #expect(fallbackChoice.kind == .system)

        // Deleted metadata wins even if a stale WAV is still present on disk.
        var deleted = meeting
        deleted.audioDeletedAt = Date()
        #expect(deleted.availableAudioTracks.isEmpty)
        #expect(AudioPlaybackModel.resolveTrack(meeting: deleted, preferredTrack: .system) == nil)

        // Stop resets playing state cleanly.
        playback.stop()
        #expect(!playback.isPlaying)
        #expect(playback.activeTrack == nil)
    }

    // MARK: - Helpers

    private func waitUntil(
        timeout: Duration = .seconds(2),
        condition: @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now + timeout
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func writeSilentWAV(to url: URL, durationSeconds: Double) throws {
        let sampleRate = 16_000
        let frameCount = Int(Double(sampleRate) * durationSeconds)
        let writer = try WAVFileWriter(url: url, sampleRate: Double(sampleRate), channelCount: 1)
        let zeros = [Int16](repeating: 0, count: frameCount)
        try zeros.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                try writer.write(base, frameCount: frameCount)
            }
        }
        try writer.finish()
    }
}

private struct DetailFixture {
    let root: URL
    let paths: Paths
    let library: MeetingLibrary
    let meeting: MeetingMetadata

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryDetailTest-\(UUID().uuidString)", isDirectory: true)
        paths = Paths(
            appSupport: root,
            recordings: root.appendingPathComponent("Recordings", isDirectory: true),
            models: root.appendingPathComponent("Models", isDirectory: true),
            logs: root.appendingPathComponent("Logs", isDirectory: true),
            vault: root.appendingPathComponent("Vault", isDirectory: true)
        )
        for url in [paths.appSupport, paths.recordings, paths.models, paths.logs, paths.vault] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        let id = UUID()
        let dir = paths.recordings.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let now = Date(timeIntervalSince1970: 1_735_560_000)
        meeting = MeetingMetadata(
            id: id,
            title: "Design Review",
            createdAt: now,
            updatedAt: now,
            macOSVersion: "15.0",
            status: .finished,
            durationSeconds: 120,
            directory: dir.path,
            tracks: []
        )
        try MeetingMetadataStore.write(meeting, to: dir)

        let asrMeta = ASRMetadata(
            engine: "parakeet-tdt-0.6b-v3",
            modelVersion: "v3",
            modelPath: paths.models.path,
            sampleRate: 16_000,
            language: "en",
            languageSource: "NaturalLanguage",
            chunkCount: 1
        )
        let transcript = Transcript(
            meetingID: id,
            meetingTitle: meeting.title,
            generatedAt: now,
            tracks: [
                TrackTranscript(
                    kind: .mic,
                    startOffsetSeconds: 0,
                    durationSeconds: 120,
                    language: "en",
                    segments: [
                        TranscriptSegment(
                            id: "mic-0",
                            startTime: 1,
                            endTime: 3,
                            text: "Hello everyone",
                            confidence: 0.95,
                            words: [],
                            warnings: [],
                            speaker: nil
                        ),
                    ],
                    warnings: [],
                    cached: false,
                    metadata: asrMeta
                ),
                TrackTranscript(
                    kind: .system,
                    startOffsetSeconds: 0,
                    durationSeconds: 120,
                    language: "en",
                    segments: [
                        TranscriptSegment(
                            id: "sys-0",
                            startTime: 4,
                            endTime: 7,
                            text: "Let us review the Q3 roadmap",
                            confidence: 0.94,
                            words: [],
                            warnings: [],
                            speaker: "spk_0"
                        ),
                    ],
                    warnings: [],
                    cached: false,
                    metadata: asrMeta
                ),
            ],
            metrics: TranscriptMetrics(
                modelLoadSeconds: 0.1,
                audioDurationSeconds: 120,
                processingSeconds: 1,
                wallTimeSeconds: 1.1,
                realTimeFactor: 0.01,
                peakMemoryBytes: 1_000_000,
                cacheHits: 0,
                cacheMisses: 1
            )
        )
        try TranscriptStore.write(transcript, to: dir)

        let registry = SpeakerRegistry(
            meetingID: id,
            speakers: [
                SpeakerInfo(id: "me", displayName: "Me", color: "#4F46E5", track: .mic, firstSeen: 1),
                SpeakerInfo(id: "spk_0", displayName: "Speaker 1", color: "#0D9488", track: .system, firstSeen: 4),
            ]
        )
        try SpeakerStore.write(registry, to: dir)

        library = try MeetingLibrary(paths: paths)
        try library.syncFromDisk(recordingsDirectory: paths.recordings)
    }

    func cleanup() {
        try? library.close()
        try? FileManager.default.removeItem(at: root)
    }
}
