import Darwin
import Foundation
import MeetingCore
import Testing

@Suite("meet CLI integration")
struct MeetCLITests {
    @Test func listShowRenameExportSummarizeAndDeleteEndToEnd() async throws {
        let fixture = try CLIFixture()
        defer { fixture.cleanup() }

        let prefix = String(fixture.meeting.id.uuidString.prefix(8))

        // 1. meet list --json
        let listResult = await fixture.run(["list", "--json"])
        #expect(listResult.succeeded, "stderr: \(listResult.stderr)")
        let listed = try parseJSONArray(listResult.stdout)
        #expect(listed.count == 1)
        #expect(listed[0]["id"] as? String == fixture.meeting.id.uuidString)
        #expect(listed[0]["processing_status"] as? String == "diarized")

        // 2. meet show <prefix> --json
        let showResult = await fixture.run(["show", prefix, "--json"])
        #expect(showResult.succeeded, "stderr: \(showResult.stderr)")
        let shown = try parseJSONObject(showResult.stdout)
        #expect(shown["id"] as? String == fixture.meeting.id.uuidString)
        #expect(shown["title"] as? String == "CLI Integration Sync")

        // 3. meet rename-speaker <prefix> spk_0 "Elena"
        let renameResult = await fixture.run(["rename-speaker", prefix, "spk_0", "Elena"])
        #expect(renameResult.succeeded, "stderr: \(renameResult.stderr)")
        #expect(renameResult.stdout.contains("Elena"))

        let afterRename = await fixture.run(["show", prefix, "--json"])
        #expect(afterRename.succeeded)
        let renamedMeeting = try parseJSONObject(afterRename.stdout)
        let participants = renamedMeeting["participants"] as? [String] ?? []
        #expect(participants.contains("Elena"))

        // 4. meet summarize <prefix> --dry-run --json
        let dryRunResult = await fixture.run(["summarize", prefix, "--dry-run", "--json"])
        #expect(dryRunResult.succeeded, "stderr: \(dryRunResult.stderr)")
        let dryRunJSON = try parseJSONObject(dryRunResult.stdout)
        #expect((dryRunJSON["turns"] as? Int ?? 0) >= 2)
        #expect((dryRunJSON["chunks"] as? Int ?? 0) == 1)

        // 5. meet summarize <prefix> --llm-url http://127.0.0.1:<port> --force --json
        let stubServer = try LoopbackLLMStubServer()
        defer { stubServer.stop() }
        let summarizeResult = await fixture.run([
            "summarize", prefix,
            "--llm-url", stubServer.baseURLString,
            "--force",
            "--json",
        ])
        #expect(summarizeResult.succeeded, "stderr: \(summarizeResult.stderr)")
        let summaryJSON = try parseJSONObject(summarizeResult.stdout)
        #expect((summaryJSON["summary"] as? String ?? "").contains("Agreed to ship v1.0"))
        #expect((summaryJSON["decisions"] as? [String]) == ["Ship v1.0 on Friday"])
        #expect((summaryJSON["action_items"] as? [[String: Any]])?.count == 1)

        let afterSummarize = await fixture.run(["show", prefix, "--json"])
        #expect(afterSummarize.succeeded)
        let summarizedMeeting = try parseJSONObject(afterSummarize.stdout)
        #expect(summarizedMeeting["processing_status"] as? String == "summarized")

        // 6. meet export <prefix> --no-reveal --delete-audio --json
        let exportResult = await fixture.run([
            "export", prefix, "--no-reveal", "--delete-audio", "--json",
        ])
        #expect(exportResult.succeeded, "stderr: \(exportResult.stderr)")
        let exportJSON = try parseJSONObject(exportResult.stdout)
        let exportPath = try #require(exportJSON["export_path"] as? String)
        #expect(FileManager.default.fileExists(atPath: exportPath))
        let exportedMarkdown = try String(contentsOfFile: exportPath, encoding: .utf8)
        #expect(exportedMarkdown.contains("Elena"))
        #expect(exportedMarkdown.contains("Agreed to ship v1.0"))

        let deletedAudio = exportJSON["deleted_audio"] as? [String] ?? []
        #expect(deletedAudio.count == 2)

        let afterExport = await fixture.run(["show", prefix, "--json"])
        #expect(afterExport.succeeded)
        let exportedMeeting = try parseJSONObject(afterExport.stdout)
        #expect(exportedMeeting["processing_status"] as? String == "exported")

        // 7. meet delete <prefix> --yes must also remove pre-upgrade transcript copies.
        let cache = fixture.paths.appSupport.appendingPathComponent("TranscriptionCache")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let entry = cache.appendingPathComponent(String(repeating: "a", count: 64) + ".json")
        try Data(#"{"text":"private transcript"}"#.utf8).write(to: entry)
        let refused = await fixture.run(["delete", prefix])
        #expect(!refused.succeeded)
        #expect(FileManager.default.fileExists(atPath: entry.path))
        let deleteResult = await fixture.run(["delete", prefix, "--yes"])
        #expect(deleteResult.succeeded, "stderr: \(deleteResult.stderr)")
        #expect(!FileManager.default.fileExists(atPath: entry.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.meeting.directory))
        #expect(FileManager.default.fileExists(atPath: exportPath))

        let emptyList = await fixture.run(["list", "--json"])
        #expect(emptyList.succeeded, "stderr: \(emptyList.stderr)")
        let remaining = try parseJSONArray(emptyList.stdout)
        #expect(remaining.isEmpty)
    }

    @Test(arguments: [false, true])
    func backupIncludesRawAudioOnlyWithOptIn(_ includeAudio: Bool) async throws {
        let fixture = try CLIFixture()
        defer { fixture.cleanup() }
        let directory = fixture.meeting.resolvedDirectory()
        try Data("other audio".utf8).write(to: directory.appendingPathComponent("extra.WaV"))
        let archive = fixture.root.appendingPathComponent("test.tar.gz")
        var arguments = ["backup", "--output", archive.path]
        if includeAudio { arguments.append("--include-audio") }
        let result = await fixture.run(arguments)
        try #require(result.succeeded, "stderr: \(result.stderr)")
        let listing = await ProcessRunner().run(
            executable: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-tzf", archive.path], timeout: 10
        )
        try #require(listing.succeeded, "stderr: \(listing.stderr)")
        let names = listing.stdout.split(separator: "\n")
        #expect(names.contains { $0.hasSuffix("/transcript.json") })
        if includeAudio {
            for file in ["mic.wav", "system.wav", "extra.WaV"] {
                #expect(names.contains { $0.hasSuffix("/" + file) })
            }
        } else {
            #expect(!names.contains { $0.lowercased().hasSuffix(".wav") })
        }
        #expect(fixture.meeting.availableAudioTracks == [.mic, .system])
    }

    @Test func retainedAudioRequiresConfirmedFullPurge() async throws {
        let fixture = try CLIFixture()
        defer { fixture.cleanup() }
        let meeting = fixture.meeting
        let kept = await fixture.run(["diarize", meeting.id.uuidString, "--one-to-one", "--keep-audio"])
        try #require(kept.succeeded, "stderr: \(kept.stderr)")
        let directory = meeting.resolvedDirectory()
        let saved = try MeetingMetadataStore.load(from: directory)
        #expect(saved.audioRetention == .keep)
        let extra = directory.appendingPathComponent("unlisted.WAV")
        try Data("extra".utf8).write(to: extra)
        let refused = await fixture.run(["purge-audio", "--all"])
        #expect(!refused.succeeded)
        let expiredOnly = await fixture.run(["purge-audio", "--yes"])
        #expect(expiredOnly.succeeded)
        #expect(meeting.availableAudioTracks == [.mic, .system])
        let purged = await fixture.run(["purge-audio", "--all", "--yes"])
        #expect(purged.succeeded, "stderr: \(purged.stderr)")
        #expect(meeting.availableAudioTracks.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: extra.path))
        #expect(try MeetingMetadataStore.load(from: directory).audioDeletedAt != nil)
        #expect(try TranscriptStore.load(from: directory).meetingID == meeting.id)
    }

    @Test func standaloneDiarizationDeletesDefaultAudioButKeepsText() async throws {
        let fixture = try CLIFixture()
        defer { fixture.cleanup() }
        let meeting = fixture.meeting
        let result = await fixture.run(["diarize", meeting.id.uuidString, "--one-to-one"])
        try #require(result.succeeded, "stderr: \(result.stderr)")
        #expect(meeting.availableAudioTracks.isEmpty)
        let text = await fixture.run(["transcript", meeting.id.uuidString, "--format", "txt"])
        #expect(text.succeeded)
        #expect(text.stdout.contains("We should ship v1.0 on Friday."))
    }

    @Test func providerKeyAndEchoedPromptStayOutOfCLIAndDiagnosticLogs() async throws {
        let fixture = try CLIFixture()
        defer { fixture.cleanup() }
        let server = try LoopbackLLMStubServer()
        defer { server.stop() }
        let result = await fixture.run([
            "llm", "check", "--provider", "openai-compatible", "--llm-url", server.baseURLString + "/reject/v1",
            "--api-key-env", "MEETSUM_TEST_KEY", "--model", "stub-qwen-4b",
            "--prompt", "synthetic-private-prompt", "--json",
        ], environmentOverrides: ["MEETSUM_TEST_KEY": "synthetic-private-key"])
        #expect(!result.succeeded)
        let report = try parseJSONObject(result.stdout)
        #expect(report["running"] as? Bool == true)
        #expect((report["error"] as? String)?.contains("401") == true)
        let staged = fixture.root.appendingPathComponent("Diagnostics")
        let copied = try DiagnosticsReport.copyRedactedLogs(from: fixture.paths.logs, to: staged)
        try #require(copied > 0)
        let log = try String(contentsOf: staged.appendingPathComponent("meet.log"), encoding: .utf8)
        for output in [result.stdout, result.stderr, log] {
            #expect(!output.contains("synthetic-private-key"))
            #expect(!output.contains("synthetic-private-prompt"))
        }
    }

    @Test func summarizeUsesSelectedModelWithoutManagedLauncher() async throws {
        let fixture = try CLIFixture()
        defer { fixture.cleanup() }
        let server = try LoopbackLLMStubServer()
        defer { server.stop() }
        let result = await fixture.run([
            "summarize", fixture.meeting.id.uuidString, "--provider", "openai-compatible",
            "--llm-url", server.baseURLString + "/v1", "--model", "stub-qwen-4b",
            "--start-llm", "--json",
        ], environmentOverrides: ["MEETSUM_LLM_BIN": fixture.root.appendingPathComponent("absent").path])
        try #require(result.succeeded, "stderr: \(result.stderr)")
        let summary = try #require(SummaryStore.loadIfPresent(from: fixture.meeting.resolvedDirectory()))
        #expect(summary.model == "stub-qwen-4b")
        #expect(summary.decisions == ["Ship v1.0 on Friday"])
    }

    @Test func backupAndRestoreAcrossRelocatedAppSupport() async throws {
        let source = try CLIFixture()
        defer { source.cleanup() }

        let targetRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryCLIRestore-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: targetRoot) }

        let archiveURL = source.root.appendingPathComponent("backup.tar.gz")

        // Ensure library DB is materialized before backup.
        let preList = await source.run(["list", "--json"])
        #expect(preList.succeeded, "stderr: \(preList.stderr)")

        let backupResult = await source.run(["backup", "--output", archiveURL.path])
        #expect(backupResult.succeeded, "stderr: \(backupResult.stderr)")
        #expect(FileManager.default.fileExists(atPath: archiveURL.path))

        let relocatedEnv: [String: String] = [
            "MEETSUM_APP_SUPPORT": targetRoot.path,
            "MEETSUM_RECORDINGS_DIR": targetRoot.appendingPathComponent("Recordings").path,
            "MEETSUM_VAULT_DIR": targetRoot.appendingPathComponent("Vault").path,
            "MEETSUM_MODELS_DIR": targetRoot.appendingPathComponent("Models").path,
            "MEETSUM_LOGS_DIR": targetRoot.appendingPathComponent("Logs").path,
        ]

        // Restore without --yes must fail safely.
        let refused = await source.run(
            ["restore", archiveURL.path],
            environmentOverrides: relocatedEnv
        )
        #expect(!refused.succeeded)
        #expect(refused.stdout.contains("--yes"))

        // Restore with --yes into relocated root.
        let restored = await source.run(
            ["restore", archiveURL.path, "--yes"],
            environmentOverrides: relocatedEnv
        )
        #expect(restored.succeeded, "stderr: \(restored.stderr)")
        #expect(restored.stdout.contains("recordings=true"))
        #expect(restored.stdout.contains("database=true"))

        // Relocated list & show resolve the restored meeting cleanly.
        let listRestored = await source.run(["list", "--json"], environmentOverrides: relocatedEnv)
        #expect(listRestored.succeeded, "stderr: \(listRestored.stderr)")
        let meetings = try parseJSONArray(listRestored.stdout)
        #expect(meetings.count == 1)
        #expect(meetings[0]["id"] as? String == source.meeting.id.uuidString)
    }

    private func parseJSONObject(_ stdout: String) throws -> [String: Any] {
        let raw = try JSONSerialization.jsonObject(with: Data(stdout.utf8))
        return try #require(raw as? [String: Any])
    }

    private func parseJSONArray(_ stdout: String) throws -> [[String: Any]] {
        let raw = try JSONSerialization.jsonObject(with: Data(stdout.utf8))
        return try #require(raw as? [[String: Any]])
    }
}

// MARK: - CLI fixture

private struct CLIFixture {
    let root: URL
    let paths: Paths
    let meeting: MeetingMetadata
    let binaryURL: URL

    init() throws {
        binaryURL = try Self.locateMeetBinary()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryCLI-\(UUID().uuidString)", isDirectory: true)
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

        try Data("RIFF0000WAVE".utf8).write(to: dir.appendingPathComponent("mic.wav"))
        try Data("RIFF0000WAVE".utf8).write(to: dir.appendingPathComponent("system.wav"))

        let now = Date(timeIntervalSince1970: 1_735_560_000)
        meeting = MeetingMetadata(
            id: id,
            title: "CLI Integration Sync",
            createdAt: now,
            updatedAt: now,
            macOSVersion: "15.0",
            status: .finished,
            durationSeconds: 95,
            directory: dir.path,
            tracks: [
                AudioTrackMetadata(
                    kind: .mic,
                    fileName: "mic.wav",
                    sampleRate: 48_000,
                    channelCount: 1,
                    durationSeconds: 95,
                    firstHostTime: nil,
                    startOffsetSeconds: 0
                ),
                AudioTrackMetadata(
                    kind: .system,
                    fileName: "system.wav",
                    sampleRate: 48_000,
                    channelCount: 2,
                    durationSeconds: 95,
                    firstHostTime: nil,
                    startOffsetSeconds: 0
                ),
            ]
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
                    durationSeconds: 95,
                    language: "en",
                    segments: [
                        TranscriptSegment(
                            id: "mic-0",
                            startTime: 2,
                            endTime: 5,
                            text: "We should ship v1.0 on Friday.",
                            confidence: 0.96,
                            words: [],
                            warnings: [],
                            speaker: "me",
                            speakerConfidence: 1,
                            overlapRatio: 0
                        ),
                    ],
                    warnings: [],
                    cached: false,
                    metadata: asrMeta
                ),
                TrackTranscript(
                    kind: .system,
                    startOffsetSeconds: 0,
                    durationSeconds: 95,
                    language: "en",
                    segments: [
                        TranscriptSegment(
                            id: "sys-0",
                            startTime: 6,
                            endTime: 10,
                            text: "Agreed, I will prepare the release notes.",
                            confidence: 0.95,
                            words: [],
                            warnings: [],
                            speaker: "spk_0",
                            speakerConfidence: 1,
                            overlapRatio: 0
                        ),
                    ],
                    warnings: [],
                    cached: false,
                    metadata: asrMeta
                ),
            ],
            metrics: TranscriptMetrics(
                modelLoadSeconds: 0.1,
                audioDurationSeconds: 95,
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
                SpeakerInfo(id: "me", displayName: "Me", color: "#4F46E5", track: .mic, firstSeen: 2),
                SpeakerInfo(id: "spk_0", displayName: "Speaker 1", color: "#0D9488", track: .system, firstSeen: 6),
            ]
        )
        try SpeakerStore.write(registry, to: dir)
    }

    func run(
        _ arguments: [String],
        environmentOverrides: [String: String]? = nil
    ) async -> ProcessResult {
        var env = ProcessInfo.processInfo.environment
        env["MEETSUM_APP_SUPPORT"] = paths.appSupport.path
        env["MEETSUM_RECORDINGS_DIR"] = paths.recordings.path
        env["MEETSUM_VAULT_DIR"] = paths.vault.path
        env["MEETSUM_MODELS_DIR"] = paths.models.path
        env["MEETSUM_LOGS_DIR"] = paths.logs.path
        if let environmentOverrides {
            for (key, value) in environmentOverrides {
                env[key] = value
            }
        }
        return await ProcessRunner().run(
            executable: binaryURL,
            arguments: arguments,
            environment: env,
            timeout: 30
        )
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }

    private static func locateMeetBinary() throws -> URL {
        // SwiftPM places test bundles and executable targets side by side in the products directory.
        let bundleURL = Bundle(for: BundleAnchor.self).bundleURL
        let productsDir = bundleURL.deletingLastPathComponent()
        let direct = productsDir.appendingPathComponent("meet")
        if FileManager.default.isExecutableFile(atPath: direct.path) {
            return direct
        }
        let parent = productsDir.deletingLastPathComponent().appendingPathComponent("meet")
        if FileManager.default.isExecutableFile(atPath: parent.path) {
            return parent
        }
        throw NSError(
            domain: "MeetCLITests",
            code: 1,
            userInfo: [
                NSLocalizedDescriptionKey: "Could not locate built 'meet' binary near \(productsDir.path)",
            ]
        )
    }
}

private final class BundleAnchor {}

// MARK: - Minimal loopback OpenAI-compatible HTTP stub

private final class LoopbackLLMStubServer: @unchecked Sendable {
    let port: UInt16
    private let listenFD: Int32
    private let queue = DispatchQueue(label: "com.nefelim584.MeetSummary.cli-llm-stub")
    private let lock = NSLock()
    private var stopped = false

    var baseURLString: String { "http://127.0.0.1:\(port)" }

    init() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0 // ephemeral port
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EADDRINUSE)
        }

        guard Darwin.listen(fd, 8) == 0 else {
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(fd, sockPtr, &boundLen)
            }
        }
        guard nameResult == 0 else {
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        self.listenFD = fd
        self.port = UInt16(bigEndian: boundAddr.sin_port)

        queue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    func stop() {
        lock.lock()
        let alreadyStopped = stopped
        stopped = true
        lock.unlock()
        guard !alreadyStopped else { return }
        Darwin.shutdown(listenFD, SHUT_RDWR)
        Darwin.close(listenFD)
    }

    deinit {
        stop()
    }

    private func acceptLoop() {
        while true {
            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                break
            }
            handleConnection(clientFD)
            Darwin.close(clientFD)
        }
    }

    private func handleConnection(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        let n = Darwin.read(fd, &buffer, buffer.count)
        guard n > 0 else { return }
        let request = String(decoding: buffer[0..<n], as: UTF8.self)
        let firstLine = request.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""

        let body: String
        var status = "200 OK"
        if firstLine.contains("/reject/v1/chat/completions") {
            // Only return 401 if the CLI actually sent the variable's value as a bearer token.
            let hasKey = request.lowercased().contains("authorization: bearer synthetic-private-key\r\n")
            status = hasKey ? "401 Unauthorized" : "403 Forbidden"
            body = #"{"error":"synthetic-private-key synthetic-private-prompt"}"#
        } else if firstLine.contains("/v1/models") {
            body = #"{"object":"list","data":[{"id":"stub-qwen-4b","object":"model"}]}"#
        } else if firstLine.contains("/v1/chat/completions") {
            let innerSummary: [String: Any] = [
                "summary": "Agreed to ship v1.0 on Friday with Elena preparing the release notes.",
                "decisions": ["Ship v1.0 on Friday"],
                "action_items": [
                    ["text": "Prepare release notes", "owner": "Elena", "due": "Friday", "timestamp": "00:00:06"],
                ],
                "open_questions": [],
                "topics": [
                    ["title": "v1.0 Release", "summary": "Target release date set to Friday."],
                ],
            ]
            let innerData = (try? JSONSerialization.data(withJSONObject: innerSummary)) ?? Data("{}".utf8)
            let innerString = String(decoding: innerData, as: UTF8.self)
            let completion: [String: Any] = [
                "id": "chatcmpl-stub",
                "object": "chat.completion",
                "model": "stub-qwen-4b",
                "choices": [
                    [
                        "index": 0,
                        "message": ["role": "assistant", "content": innerString],
                        "finish_reason": "stop",
                    ],
                ],
                "usage": [
                    "prompt_tokens": 120,
                    "completion_tokens": 80,
                    "total_tokens": 200,
                ],
            ]
            let data = (try? JSONSerialization.data(withJSONObject: completion)) ?? Data("{}".utf8)
            body = String(decoding: data, as: UTF8.self)
        } else {
            body = #"{"status":"ok"}"#
        }

        let response = "HTTP/1.1 \(status)\r\n"
            + "Content-Type: application/json\r\n"
            + "Content-Length: \(body.utf8.count)\r\n"
            + "Connection: close\r\n\r\n"
            + body
        response.utf8.withContiguousStorageIfAvailable { ptr in
            var sent = 0
            while sent < ptr.count {
                let written = Darwin.write(fd, ptr.baseAddress!.advanced(by: sent), ptr.count - sent)
                if written <= 0 { break }
                sent += written
            }
        }
    }
}
