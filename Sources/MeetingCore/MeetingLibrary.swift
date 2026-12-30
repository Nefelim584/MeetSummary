import Darwin
import Foundation
import GRDB

public struct LibrarySyncReport: Sendable, Equatable {
    public var updated: Int
    public var skipped: Int
    public var pruned: Int

    public init(updated: Int, skipped: Int, pruned: Int) {
        self.updated = updated
        self.skipped = skipped
        self.pruned = pruned
    }
}

public enum LibraryArtifactKind: String, Codable, Sendable, CaseIterable {
    case transcript
    case speakers
    case summary
    case notes
    case export
}

public struct LibraryArtifact: Codable, Sendable, Equatable {
    public var kind: LibraryArtifactKind
    public var path: String?
    public var status: String
    public var modelVersion: String?
    public var updatedAt: Date?

    public init(
        kind: LibraryArtifactKind,
        path: String?,
        status: String,
        modelVersion: String? = nil,
        updatedAt: Date? = nil
    ) {
        self.kind = kind
        self.path = path
        self.status = status
        self.modelVersion = modelVersion
        self.updatedAt = updatedAt
    }
}

public struct LibrarySpeaker: Codable, Sendable, Equatable {
    public var id: String
    public var displayName: String
    public var color: String
    public var track: TrackKind?
    public var firstSeen: Double?

    public init(
        id: String,
        displayName: String,
        color: String,
        track: TrackKind? = nil,
        firstSeen: Double? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.color = color
        self.track = track
        self.firstSeen = firstSeen
    }
}

public struct LibraryMeeting: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var title: String
    public var createdAt: Date
    public var updatedAt: Date
    public var durationSeconds: Double
    public var status: MeetingStatus
    public var processingStatus: String
    public var directory: String
    public var error: String?
    public var participants: [String]
    public var transcriptPath: String?
    public var summaryPath: String?
    public var notesPath: String?
    public var asrVersion: String?
    public var diarizationVersion: String?
    public var llmVersion: String?
    public var appVersion: String
    public var macOSVersion: String
    public var tracks: [AudioTrackMetadata]
    public var speakers: [LibrarySpeaker]
    public var artifacts: [LibraryArtifact]

    public init(
        id: UUID,
        title: String,
        createdAt: Date,
        updatedAt: Date,
        durationSeconds: Double,
        status: MeetingStatus,
        processingStatus: String,
        directory: String,
        error: String? = nil,
        participants: [String] = [],
        transcriptPath: String? = nil,
        summaryPath: String? = nil,
        notesPath: String? = nil,
        asrVersion: String? = nil,
        diarizationVersion: String? = nil,
        llmVersion: String? = nil,
        appVersion: String = AppInfo.version,
        macOSVersion: String,
        tracks: [AudioTrackMetadata] = [],
        speakers: [LibrarySpeaker] = [],
        artifacts: [LibraryArtifact] = []
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.durationSeconds = durationSeconds
        self.status = status
        self.processingStatus = processingStatus
        self.directory = directory
        self.error = error
        self.participants = participants
        self.transcriptPath = transcriptPath
        self.summaryPath = summaryPath
        self.notesPath = notesPath
        self.asrVersion = asrVersion
        self.diarizationVersion = diarizationVersion
        self.llmVersion = llmVersion
        self.appVersion = appVersion
        self.macOSVersion = macOSVersion
        self.tracks = tracks
        self.speakers = speakers
        self.artifacts = artifacts
    }

    public func artifact(_ kind: LibraryArtifactKind) -> LibraryArtifact? {
        artifacts.first { $0.kind == kind }
    }
}

public enum MeetingLibraryError: Error, LocalizedError, Sendable {
    case openFailed(String)
    case migrationFailed(String)
    case queryFailed(String)
    case deleteFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let message):
            return "could not open meeting library: \(message)"
        case .migrationFailed(let message):
            return "could not migrate meeting library: \(message)"
        case .queryFailed(let message):
            return "meeting library query failed: \(message)"
        case .deleteFailed(let message):
            return "could not delete meeting: \(message)"
        }
    }
}

public final class MeetingLibrary: @unchecked Sendable {
    public let databaseURL: URL
    private let canonicalPath: String
    private let dbQueue: DatabaseQueue
    private let stateLock = NSLock()
    private var closed = false

    public init(databaseURL: URL) throws {
        self.databaseURL = databaseURL
        self.canonicalPath = Self.canonicalDatabasePath(for: databaseURL)
        do {
            try FileManager.default.createDirectory(
                at: databaseURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            var configuration = Configuration()
            configuration.prepareDatabase { db in
                try db.execute(sql: "PRAGMA journal_mode = WAL")
                try db.execute(sql: "PRAGMA synchronous = NORMAL")
            }
            self.dbQueue = try DatabaseQueue(path: databaseURL.path, configuration: configuration)
        } catch {
            throw MeetingLibraryError.openFailed(error.localizedDescription)
        }

        ActiveLibraryRegistry.shared.register(canonicalPath)
        do {
            try Self.migrator.migrate(dbQueue)
        } catch {
            ActiveLibraryRegistry.shared.unregister(canonicalPath)
            try? dbQueue.close()
            throw MeetingLibraryError.migrationFailed(error.localizedDescription)
        }
    }

    deinit {
        let shouldUnregister = stateLock.withLock { () -> Bool in
            guard !closed else { return false }
            closed = true
            return true
        }
        if shouldUnregister {
            ActiveLibraryRegistry.shared.unregister(canonicalPath)
        }
    }

    /// Explicitly closes the SQLite connection and releases the in-process active marker
    /// so operations like `MeetingBackupService.restoreBackup` can replace the file safely.
    public func close() throws {
        let shouldClose = stateLock.withLock { () -> Bool in
            guard !closed else { return false }
            closed = true
            return true
        }
        guard shouldClose else { return }
        ActiveLibraryRegistry.shared.unregister(canonicalPath)
        try dbQueue.close()
    }

    public static func hasActiveConnection(at databaseURL: URL) -> Bool {
        ActiveLibraryRegistry.shared.isActive(canonicalDatabasePath(for: databaseURL))
    }

    private static func canonicalDatabasePath(for url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    public convenience init(paths: Paths) throws {
        try self.init(databaseURL: paths.libraryDatabase)
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1-library") { db in
            try db.execute(sql: """
                CREATE TABLE meetings (
                    id TEXT PRIMARY KEY NOT NULL,
                    title TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL,
                    duration_seconds REAL NOT NULL,
                    status TEXT NOT NULL,
                    processing_status TEXT NOT NULL,
                    directory TEXT NOT NULL,
                    error TEXT,
                    participants TEXT NOT NULL DEFAULT '[]',
                    transcript_path TEXT,
                    summary_path TEXT,
                    notes_path TEXT,
                    asr_version TEXT,
                    diarization_version TEXT,
                    llm_version TEXT,
                    app_version TEXT NOT NULL,
                    macos_version TEXT NOT NULL
                )
                """)
            try db.execute(sql: """
                CREATE TABLE tracks (
                    meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
                    kind TEXT NOT NULL,
                    file_name TEXT NOT NULL,
                    sample_rate REAL NOT NULL,
                    channel_count INTEGER NOT NULL,
                    duration_seconds REAL NOT NULL,
                    first_host_time INTEGER,
                    start_offset_seconds REAL NOT NULL,
                    PRIMARY KEY (meeting_id, kind)
                )
                """)
            try db.execute(sql: """
                CREATE TABLE speakers (
                    meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
                    speaker_id TEXT NOT NULL,
                    display_name TEXT NOT NULL,
                    color TEXT NOT NULL,
                    track TEXT,
                    first_seen REAL,
                    PRIMARY KEY (meeting_id, speaker_id)
                )
                """)
            try db.execute(sql: """
                CREATE TABLE artifacts (
                    meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
                    kind TEXT NOT NULL,
                    path TEXT,
                    status TEXT NOT NULL,
                    model_version TEXT,
                    updated_at REAL,
                    PRIMARY KEY (meeting_id, kind)
                )
                """)
            try db.execute(sql: "CREATE INDEX idx_meetings_created_at ON meetings(created_at DESC)")
            try db.execute(sql: "CREATE INDEX idx_meetings_status ON meetings(status, created_at DESC)")
            try db.execute(sql: "CREATE INDEX idx_meetings_title ON meetings(title)")
            try db.execute(sql: "CREATE INDEX idx_meetings_transcript ON meetings(transcript_path)")
            try db.execute(sql: "CREATE INDEX idx_meetings_summary ON meetings(summary_path)")
            try db.execute(sql: "CREATE INDEX idx_artifacts_meeting_kind ON artifacts(meeting_id, kind)")
        }
        migrator.registerMigration("v2-library-indexes-and-sync") { db in
            try db.execute(sql: "DROP INDEX IF EXISTS idx_artifacts_meeting_kind")
            try db.execute(sql: "DROP INDEX IF EXISTS idx_meetings_transcript")
            try db.execute(sql: "DROP INDEX IF EXISTS idx_meetings_summary")
            try db.execute(sql: "ALTER TABLE meetings ADD COLUMN sync_fingerprint TEXT")
        }
        return migrator
    }

    // MARK: - Synchronization

    /// Incrementally synchronizes meeting directories into the library, skipping unchanged
    /// directories and pruning rows whose recording folders no longer exist on disk.
    public func syncFromDisk(recordingsDirectory: URL) throws {
        _ = try syncFromDiskReportingStats(recordingsDirectory: recordingsDirectory)
    }

    @discardableResult
    public func syncFromDiskReportingStats(recordingsDirectory: URL) throws -> LibrarySyncReport {
        let existingFingerprints: [String: String?]
        do {
            existingFingerprints = try dbQueue.read { db in
                let rows = try Row.fetchAll(db, sql: "SELECT id, sync_fingerprint FROM meetings")
                var map: [String: String?] = [:]
                map.reserveCapacity(rows.count)
                for row in rows {
                    if let id: String = row["id"] {
                        map[id] = row["sync_fingerprint"] as String?
                    }
                }
                return map
            }
        } catch {
            throw MeetingLibraryError.queryFailed(error.localizedDescription)
        }

        let fileManager = FileManager.default
        let candidateDirectories: [URL]
        if let entries = try? fileManager.contentsOfDirectory(
            at: recordingsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            candidateDirectories = entries.filter { url in
                (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            }
        } else {
            candidateDirectories = []
        }

        var diskIDs: Set<String> = []
        var snapshotsToUpsert: [Snapshot] = []
        var skipped = 0

        for directory in candidateDirectories {
            let metadataFile = directory.appendingPathComponent(MeetingMetadataStore.fileName)
            guard fileManager.fileExists(atPath: metadataFile.path) else { continue }

            let fingerprint = Self.directoryFingerprint(for: directory)
            // Fast path: folder name matches a known meeting UUID and its fingerprint is unchanged.
            if let folderUUID = UUID(uuidString: directory.lastPathComponent) {
                let idString = folderUUID.uuidString
                if let stored = existingFingerprints[idString], stored == fingerprint {
                    diskIDs.insert(idString)
                    skipped += 1
                    continue
                }
            }

            guard let metadata = try? MeetingMetadataStore.load(from: directory) else {
                continue
            }
            let idString = metadata.id.uuidString
            diskIDs.insert(idString)
            if let stored = existingFingerprints[idString], stored == fingerprint {
                skipped += 1
                continue
            }
            snapshotsToUpsert.append(Self.snapshot(metadata, fingerprint: fingerprint))
        }

        let idsToPrune = existingFingerprints.keys.filter { !diskIDs.contains($0) }

        guard !snapshotsToUpsert.isEmpty || !idsToPrune.isEmpty else {
            return LibrarySyncReport(updated: 0, skipped: skipped, pruned: 0)
        }

        do {
            try dbQueue.write { db in
                for id in idsToPrune {
                    try db.execute(
                        sql: "DELETE FROM meetings WHERE id = ?",
                        arguments: [id]
                    )
                }
                for snapshot in snapshotsToUpsert {
                    try Self.upsert(snapshot, in: db)
                }
            }
        } catch {
            throw MeetingLibraryError.queryFailed(error.localizedDescription)
        }

        return LibrarySyncReport(
            updated: snapshotsToUpsert.count,
            skipped: skipped,
            pruned: idsToPrune.count
        )
    }

    public func refresh(meeting: MeetingMetadata) throws {
        let directory = URL(fileURLWithPath: meeting.directory, isDirectory: true)
        let fingerprint = Self.directoryFingerprint(for: directory)
        let snapshot = Self.snapshot(meeting, fingerprint: fingerprint)
        do {
            try dbQueue.write { db in
                try Self.upsert(snapshot, in: db)
            }
        } catch {
            throw MeetingLibraryError.queryFailed(error.localizedDescription)
        }
    }

    // MARK: - Queries

    public func meetings(limit: Int? = nil) throws -> [LibraryMeeting] {
        try dbQueue.read { db in
            var sql = "SELECT * FROM meetings ORDER BY created_at DESC"
            var arguments: [DatabaseValueConvertible] = []
            if let limit {
                sql += " LIMIT ?"
                arguments.append(limit)
            }
            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
            return try Self.loadMeetings(from: rows, db: db)
        }
    }

    public func meeting(id: UUID) throws -> LibraryMeeting? {
        try dbQueue.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT * FROM meetings WHERE id = ?",
                arguments: [id.uuidString]
            ) else {
                return nil
            }
            return try Self.loadMeetings(from: [row], db: db).first
        }
    }

    public func find(prefix: String) throws -> LibraryMeeting {
        let normalized = prefix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else {
            throw MeetingStoreError.notFound(prefix)
        }
        let escaped = normalized
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        let rows = try dbQueue.read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT id FROM meetings WHERE lower(id) LIKE ? ESCAPE '\\' ORDER BY created_at DESC LIMIT 3",
                arguments: [escaped + "%"]
            )
        }
        guard !rows.isEmpty else {
            throw MeetingStoreError.notFound(prefix)
        }
        guard rows.count == 1 else {
            throw MeetingStoreError.ambiguous(prefix, rows.count)
        }
        guard
            let rawID: String = rows[0]["id"],
            let id = UUID(uuidString: rawID),
            let meeting = try meeting(id: id)
        else {
            throw MeetingStoreError.notFound(prefix)
        }
        return meeting
    }

    // MARK: - Mutations

    public func updateStatus(
        meetingID: UUID,
        status: MeetingStatus,
        processingStatus: String? = nil
    ) throws {
        do {
            try dbQueue.write { db in
                try db.execute(
                    sql: "UPDATE meetings SET status = ?, processing_status = ?, updated_at = ? WHERE id = ?",
                    arguments: [
                        status.rawValue,
                        processingStatus ?? status.rawValue,
                        Date().timeIntervalSince1970,
                        meetingID.uuidString,
                    ]
                )
            }
        } catch {
            throw MeetingLibraryError.queryFailed(error.localizedDescription)
        }
    }

    public func recordExport(
        meetingID: UUID,
        path: URL,
        notesPath: URL?,
        modelVersion: String? = nil
    ) throws {
        do {
            try dbQueue.write { db in
                let now = Date().timeIntervalSince1970
                try Self.upsertArtifact(
                    meetingID: meetingID,
                    kind: .export,
                    path: path.path,
                    status: "ready",
                    modelVersion: modelVersion,
                    updatedAt: now,
                    db: db
                )
                if let notesPath {
                    let fingerprint = Self.directoryFingerprint(
                        for: notesPath.deletingLastPathComponent()
                    )
                    try db.execute(
                        sql: """
                            UPDATE meetings
                            SET notes_path = ?, processing_status = 'exported', updated_at = ?, sync_fingerprint = ?
                            WHERE id = ?
                            """,
                        arguments: [notesPath.path, now, fingerprint, meetingID.uuidString]
                    )
                    try Self.upsertArtifact(
                        meetingID: meetingID,
                        kind: .notes,
                        path: notesPath.path,
                        status: "ready",
                        updatedAt: now,
                        db: db
                    )
                } else {
                    try db.execute(
                        sql: "UPDATE meetings SET processing_status = 'exported', updated_at = ? WHERE id = ?",
                        arguments: [now, meetingID.uuidString]
                    )
                }
            }
        } catch {
            throw MeetingLibraryError.queryFailed(error.localizedDescription)
        }
    }

    public func delete(
        meetingID: UUID,
        recordingsDirectory: URL,
        deleteFiles: Bool,
        deleteExport: Bool = false
    ) throws {
        let meeting = try meeting(id: meetingID)
        do {
            try dbQueue.write { db in
                try db.execute(
                    sql: "DELETE FROM meetings WHERE id = ?",
                    arguments: [meetingID.uuidString]
                )
            }
            if deleteFiles {
                let directory = recordingsDirectory.appendingPathComponent(
                    meetingID.uuidString,
                    isDirectory: true
                )
                if FileManager.default.fileExists(atPath: directory.path) {
                    try FileManager.default.removeItem(at: directory)
                }
            }
            if deleteExport,
               let export = meeting?.artifact(.export)?.path {
                try? FileManager.default.removeItem(atPath: export)
            }
        } catch {
            throw MeetingLibraryError.deleteFailed(error.localizedDescription)
        }
    }

    // MARK: - Snapshot import

    private struct Snapshot {
        var meeting: MeetingMetadata
        var participants: [String]
        var transcriptPath: String?
        var summaryPath: String?
        var notesPath: String?
        var asrVersion: String?
        var diarizationVersion: String?
        var llmVersion: String?
        var speakers: [LibrarySpeaker]
        var artifacts: [LibraryArtifact]
        var syncFingerprint: String

        func resolvedProcessingStatus(hasExportArtifact: Bool) -> String {
            switch meeting.status {
            case .recording:
                return "recording"
            case .failed:
                return "failed"
            case .cancelled:
                return "cancelled"
            case .finished:
                if hasExportArtifact {
                    return "exported"
                } else if summaryPath != nil {
                    return "summarized"
                } else if transcriptPath != nil && diarizationVersion != nil {
                    return "diarized"
                } else if transcriptPath != nil {
                    return "transcribed"
                } else {
                    return "finished"
                }
            }
        }
    }

    private static let fingerprintedFiles = [
        MeetingMetadataStore.fileName,
        TranscriptStore.fileName,
        SpeakerStore.fileName,
        "summary.json",
        "notes.md",
    ]

    /// Fast syscall-only fingerprint combining the canonical directory path with each
    /// tracked metadata/artifact file's nanosecond mtime and byte size.
    private static func directoryFingerprint(for directory: URL) -> String {
        let canonicalDir = directory.standardizedFileURL.path
        var parts: [String] = [canonicalDir]
        parts.reserveCapacity(1 + fingerprintedFiles.count)
        for name in fingerprintedFiles {
            let filePath = directory.appendingPathComponent(name).path
            var info = stat()
            if stat(filePath, &info) == 0 {
                parts.append(
                    "\(name):\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec):\(info.st_size)"
                )
            } else {
                parts.append("\(name):missing")
            }
        }
        return parts.joined(separator: "|")
    }

    private static func snapshot(_ meeting: MeetingMetadata, fingerprint: String) -> Snapshot {
        let directory = URL(fileURLWithPath: meeting.directory, isDirectory: true)
        let transcriptURL = directory.appendingPathComponent(TranscriptStore.fileName)
        let speakersURL = directory.appendingPathComponent(SpeakerStore.fileName)
        let summaryURL = directory.appendingPathComponent("summary.json")
        let notesURL = directory.appendingPathComponent("notes.md")

        let transcript = try? TranscriptStore.load(from: directory)
        let summary = SummaryStore.loadIfPresent(from: directory)
        let registry = try? SpeakerStore.load(from: directory)
        let fileManager = FileManager.default
        let transcriptPath = fileManager.fileExists(atPath: transcriptURL.path) ? transcriptURL.path : nil
        let speakersPath = fileManager.fileExists(atPath: speakersURL.path) ? speakersURL.path : nil
        let summaryPath = fileManager.fileExists(atPath: summaryURL.path) ? summaryURL.path : nil
        let notesPath = fileManager.fileExists(atPath: notesURL.path) ? notesURL.path : nil

        let asrVersion = transcript.flatMap { transcript -> String? in
            guard let metadata = transcript.tracks.first?.metadata else { return nil }
            return "\(metadata.engine) \(metadata.modelVersion)"
        }
        let speakers: [LibrarySpeaker]
        if let registry {
            speakers = registry.speakers.map {
                LibrarySpeaker(
                    id: $0.id,
                    displayName: $0.displayName,
                    color: $0.color,
                    track: $0.track,
                    firstSeen: $0.firstSeen
                )
            }
        } else {
            speakers = derivedSpeakers(from: transcript)
        }

        let llmVersion = summary?.model

        let diarizationVersion: String?
        if speakers.contains(where: { $0.id.hasPrefix("spk_") || $0.id.hasPrefix("mic_spk_") }) {
            diarizationVersion = "pyannote community-1"
        } else if speakers.contains(where: { $0.id == "me" || $0.id == "them" }) {
            diarizationVersion = "labels-only"
        } else {
            diarizationVersion = nil
        }

        var artifacts: [LibraryArtifact] = []
        artifacts.append(LibraryArtifact(
            kind: .transcript,
            path: transcriptPath,
            status: transcriptPath == nil ? "missing" : "ready",
            modelVersion: asrVersion
        ))
        artifacts.append(LibraryArtifact(
            kind: .speakers,
            path: speakersPath,
            status: speakersPath == nil ? "missing" : "ready",
            modelVersion: diarizationVersion
        ))
        artifacts.append(LibraryArtifact(
            kind: .summary,
            path: summaryPath,
            status: summaryPath == nil ? "missing" : "ready",
            modelVersion: llmVersion
        ))
        artifacts.append(LibraryArtifact(
            kind: .notes,
            path: notesPath,
            status: notesPath == nil ? "missing" : "ready"
        ))

        return Snapshot(
            meeting: meeting,
            participants: speakers.map(\.displayName),
            transcriptPath: transcriptPath,
            summaryPath: summaryPath,
            notesPath: notesPath,
            asrVersion: asrVersion,
            diarizationVersion: diarizationVersion,
            llmVersion: llmVersion,
            speakers: speakers,
            artifacts: artifacts,
            syncFingerprint: fingerprint
        )
    }

    private static func derivedSpeakers(from transcript: Transcript?) -> [LibrarySpeaker] {
        guard let transcript else { return [] }
        var order: [String] = []
        for track in transcript.tracks {
            for segment in track.segments {
                for id in ([segment.speaker].compactMap { $0 } + segment.words.compactMap(\.speaker)) {
                    if !order.contains(id) {
                        order.append(id)
                    }
                }
            }
        }
        return order.enumerated().map { index, id in
            LibrarySpeaker(
                id: id,
                displayName: SpeakerStore.defaultDisplayName(for: id),
                color: SpeakerStore.color(forIndex: index),
                track: nil,
                firstSeen: nil
            )
        }
    }

    private static func upsert(_ snapshot: Snapshot, in db: Database) throws {
        let meeting = snapshot.meeting
        let hasExportArtifact = try Row.fetchOne(
            db,
            sql: "SELECT 1 FROM artifacts WHERE meeting_id = ? AND kind = ? AND status = 'ready' AND path IS NOT NULL LIMIT 1",
            arguments: [meeting.id.uuidString, LibraryArtifactKind.export.rawValue]
        ) != nil
        let processingStatus = snapshot.resolvedProcessingStatus(
            hasExportArtifact: hasExportArtifact
        )
        let participants = String(decoding: try JSONEncoder().encode(snapshot.participants), as: UTF8.self)
        try db.execute(sql: """
            INSERT INTO meetings (
                id, title, created_at, updated_at, duration_seconds, status, processing_status,
                directory, error, participants, transcript_path, summary_path, notes_path,
                asr_version, diarization_version, llm_version, app_version, macos_version,
                sync_fingerprint
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                title = excluded.title,
                created_at = excluded.created_at,
                updated_at = excluded.updated_at,
                duration_seconds = excluded.duration_seconds,
                status = excluded.status,
                processing_status = excluded.processing_status,
                directory = excluded.directory,
                error = excluded.error,
                participants = excluded.participants,
                transcript_path = excluded.transcript_path,
                summary_path = excluded.summary_path,
                notes_path = excluded.notes_path,
                asr_version = excluded.asr_version,
                diarization_version = excluded.diarization_version,
                llm_version = excluded.llm_version,
                app_version = excluded.app_version,
                macos_version = excluded.macos_version,
                sync_fingerprint = excluded.sync_fingerprint
            """, arguments: [
                meeting.id.uuidString,
                meeting.title,
                meeting.createdAt.timeIntervalSince1970,
                meeting.updatedAt.timeIntervalSince1970,
                meeting.durationSeconds,
                meeting.status.rawValue,
                processingStatus,
                meeting.directory,
                meeting.error,
                participants,
                snapshot.transcriptPath,
                snapshot.summaryPath,
                snapshot.notesPath,
                snapshot.asrVersion,
                snapshot.diarizationVersion,
                snapshot.llmVersion,
                meeting.appVersion,
                meeting.macOSVersion,
                snapshot.syncFingerprint,
            ])

        try db.execute(
            sql: "DELETE FROM tracks WHERE meeting_id = ?",
            arguments: [meeting.id.uuidString]
        )
        for track in meeting.tracks {
            try db.execute(sql: """
                INSERT INTO tracks (
                    meeting_id, kind, file_name, sample_rate, channel_count,
                    duration_seconds, first_host_time, start_offset_seconds
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [
                    meeting.id.uuidString,
                    track.kind.rawValue,
                    track.fileName,
                    track.sampleRate,
                    track.channelCount,
                    track.durationSeconds,
                    track.firstHostTime.map { Int64(bitPattern: $0) },
                    track.startOffsetSeconds,
                ])
        }

        try db.execute(
            sql: "DELETE FROM speakers WHERE meeting_id = ?",
            arguments: [meeting.id.uuidString]
        )
        for speaker in snapshot.speakers {
            try db.execute(sql: """
                INSERT INTO speakers (meeting_id, speaker_id, display_name, color, track, first_seen)
                VALUES (?, ?, ?, ?, ?, ?)
                """, arguments: [
                    meeting.id.uuidString,
                    speaker.id,
                    speaker.displayName,
                    speaker.color,
                    speaker.track?.rawValue,
                    speaker.firstSeen,
                ])
        }

        for artifact in snapshot.artifacts {
            try upsertArtifact(
                meetingID: meeting.id,
                kind: artifact.kind,
                path: artifact.path,
                status: artifact.status,
                modelVersion: artifact.modelVersion,
                updatedAt: Date().timeIntervalSince1970,
                db: db
            )
        }
    }

    private static func upsertArtifact(
        meetingID: UUID,
        kind: LibraryArtifactKind,
        path: String?,
        status: String,
        modelVersion: String? = nil,
        updatedAt: TimeInterval,
        db: Database
    ) throws {
        try db.execute(sql: """
            INSERT INTO artifacts (meeting_id, kind, path, status, model_version, updated_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(meeting_id, kind) DO UPDATE SET
                path = excluded.path,
                status = excluded.status,
                model_version = excluded.model_version,
                updated_at = excluded.updated_at
            """, arguments: [
                meetingID.uuidString,
                kind.rawValue,
                path,
                status,
                modelVersion,
                updatedAt,
            ])
    }

    // MARK: - Row loading (batched 4-query fetch)

    private static func loadMeetings(from rows: [Row], db: Database) throws -> [LibraryMeeting] {
        guard !rows.isEmpty else { return [] }

        let ids: [String] = try rows.map { row in
            guard let rawID: String = row["id"], UUID(uuidString: rawID) != nil else {
                throw MeetingLibraryError.queryFailed("invalid meeting id")
            }
            return rawID
        }

        var tracksByMeeting: [String: [AudioTrackMetadata]] = [:]
        var speakersByMeeting: [String: [LibrarySpeaker]] = [:]
        var artifactsByMeeting: [String: [LibraryArtifact]] = [:]

        // Chunk IN-clauses by 500 to stay comfortably under SQLite's bind parameter limit.
        let chunkSize = 500
        for start in stride(from: 0, to: ids.count, by: chunkSize) {
            let chunk = Array(ids[start..<min(start + chunkSize, ids.count)])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            let args = StatementArguments(chunk)

            let trackRows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM tracks WHERE meeting_id IN (\(placeholders)) ORDER BY kind",
                arguments: args
            )
            for row in trackRows {
                guard
                    let meetingID: String = row["meeting_id"],
                    let kind = TrackKind(rawValue: row["kind"]),
                    let fileName: String = row["file_name"]
                else {
                    continue
                }
                let track = AudioTrackMetadata(
                    kind: kind,
                    fileName: fileName,
                    sampleRate: row["sample_rate"],
                    channelCount: row["channel_count"],
                    durationSeconds: row["duration_seconds"],
                    firstHostTime: (row["first_host_time"] as Int64?).map { UInt64(bitPattern: $0) },
                    startOffsetSeconds: row["start_offset_seconds"]
                )
                tracksByMeeting[meetingID, default: []].append(track)
            }

            let speakerRows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM speakers WHERE meeting_id IN (\(placeholders)) ORDER BY first_seen, speaker_id",
                arguments: args
            )
            for row in speakerRows {
                guard let meetingID: String = row["meeting_id"] else { continue }
                let speaker = LibrarySpeaker(
                    id: row["speaker_id"],
                    displayName: row["display_name"],
                    color: row["color"],
                    track: (row["track"] as String?).flatMap(TrackKind.init(rawValue:)),
                    firstSeen: row["first_seen"]
                )
                speakersByMeeting[meetingID, default: []].append(speaker)
            }

            let artifactRows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM artifacts WHERE meeting_id IN (\(placeholders)) ORDER BY kind",
                arguments: args
            )
            for row in artifactRows {
                guard
                    let meetingID: String = row["meeting_id"],
                    let kind = LibraryArtifactKind(rawValue: row["kind"])
                else {
                    continue
                }
                let artifact = LibraryArtifact(
                    kind: kind,
                    path: row["path"],
                    status: row["status"],
                    modelVersion: row["model_version"],
                    updatedAt: (row["updated_at"] as Double?).map(Date.init(timeIntervalSince1970:))
                )
                artifactsByMeeting[meetingID, default: []].append(artifact)
            }
        }

        let decoder = JSONDecoder()
        return try rows.map { row in
            guard
                let rawID: String = row["id"],
                let id = UUID(uuidString: rawID),
                let status = MeetingStatus(rawValue: row["status"])
            else {
                throw MeetingLibraryError.queryFailed("invalid meeting row")
            }
            let participantsData = (row["participants"] as String? ?? "[]").data(using: .utf8) ?? Data()
            let participants = (try? decoder.decode([String].self, from: participantsData)) ?? []

            return LibraryMeeting(
                id: id,
                title: row["title"],
                createdAt: Date(timeIntervalSince1970: row["created_at"]),
                updatedAt: Date(timeIntervalSince1970: row["updated_at"]),
                durationSeconds: row["duration_seconds"],
                status: status,
                processingStatus: row["processing_status"],
                directory: row["directory"],
                error: row["error"],
                participants: participants,
                transcriptPath: row["transcript_path"],
                summaryPath: row["summary_path"],
                notesPath: row["notes_path"],
                asrVersion: row["asr_version"],
                diarizationVersion: row["diarization_version"],
                llmVersion: row["llm_version"],
                appVersion: row["app_version"],
                macOSVersion: row["macos_version"],
                tracks: tracksByMeeting[rawID] ?? [],
                speakers: speakersByMeeting[rawID] ?? [],
                artifacts: artifactsByMeeting[rawID] ?? []
            )
        }
    }
}

public extension Paths {
    var libraryDatabase: URL {
        appSupport.appendingPathComponent("library.sqlite", isDirectory: false)
    }
}

private final class ActiveLibraryRegistry: @unchecked Sendable {
    static let shared = ActiveLibraryRegistry()

    private let lock = NSLock()
    private var activeCounts: [String: Int] = [:]

    func register(_ path: String) {
        lock.withLock {
            activeCounts[path, default: 0] += 1
        }
    }

    func unregister(_ path: String) {
        lock.withLock {
            guard let current = activeCounts[path] else { return }
            if current <= 1 {
                activeCounts.removeValue(forKey: path)
            } else {
                activeCounts[path] = current - 1
            }
        }
    }

    func isActive(_ path: String) -> Bool {
        lock.withLock { (activeCounts[path] ?? 0) > 0 }
    }
}
