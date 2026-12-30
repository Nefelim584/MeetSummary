import Foundation
import MeetingCore
import Testing

@Suite("Meeting backup")
struct MeetingBackupTests {
    @Test func roundTripsRecordingsAndDatabase() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let appSupport = root.appendingPathComponent("AppSupport", isDirectory: true)
        let meetingID = UUID()
        let meetingDirectory = appSupport
            .appendingPathComponent("Recordings", isDirectory: true)
            .appendingPathComponent(meetingID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: meetingDirectory,
            withIntermediateDirectories: true
        )
        try Data("audio".utf8).write(
            to: meetingDirectory.appendingPathComponent("mic.wav")
        )
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        let database = appSupport.appendingPathComponent("library.sqlite")
        try runSQLite(database, sql: "CREATE TABLE t(x); INSERT INTO t VALUES (42);")

        let archive = root.appendingPathComponent("backup.tar.gz")
        let result = try MeetingBackupService.createBackup(
            appSupport: appSupport,
            destination: archive
        )
        #expect(result.includedRecordings)
        #expect(result.includedDatabase)
        #expect(FileManager.default.fileExists(atPath: archive.path))

        try FileManager.default.removeItem(
            at: appSupport.appendingPathComponent("Recordings", isDirectory: true)
        )
        try FileManager.default.removeItem(at: database)

        let restored = try MeetingBackupService.restoreBackup(
            archive: archive,
            appSupport: appSupport
        )
        #expect(restored.restoredRecordings)
        #expect(restored.restoredDatabase)
        #expect(!FileManager.default.fileExists(
            atPath: meetingDirectory.appendingPathComponent("mic.wav").path
        ))
        #expect(try sqliteValue(database) == "42")
    }

    @Test func handlesSingleQuotesInBackupAndDatabasePaths() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let appSupport = root.appendingPathComponent("O'Brien's Support", isDirectory: true)
        let recordings = appSupport.appendingPathComponent("Recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)
        try Data("voice".utf8).write(to: recordings.appendingPathComponent("sample.txt"))

        let database = appSupport.appendingPathComponent("library.sqlite")
        try runSQLite(database, sql: "CREATE TABLE t(x); INSERT INTO t VALUES ('ok');")

        let archive = root
            .appendingPathComponent("User's Backups", isDirectory: true)
            .appendingPathComponent("meeting's-backup.tar.gz")

        let result = try MeetingBackupService.createBackup(
            appSupport: appSupport,
            destination: archive
        )
        #expect(result.includedRecordings)
        #expect(result.includedDatabase)

        let restoredRoot = root.appendingPathComponent("Restored 'Target'", isDirectory: true)
        let restored = try MeetingBackupService.restoreBackup(
            archive: archive,
            appSupport: restoredRoot
        )
        #expect(restored.restoredRecordings)
        #expect(restored.restoredDatabase)
        #expect(try sqliteValue(restoredRoot.appendingPathComponent("library.sqlite")) == "ok")
    }

    @Test func atomicOverwriteReplacesCleanlyAndPreservesOldBackupOnFailure() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let appSupport = root.appendingPathComponent("AppSupport", isDirectory: true)
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)

        let archive = root.appendingPathComponent("existing.tar.gz")
        let sentinel = Data("previous-good-backup".utf8)
        try sentinel.write(to: archive)

        // Write a corrupt non-SQLite file so GRDB backup fails midway.
        let corruptDB = appSupport.appendingPathComponent("library.sqlite")
        try Data("not a valid sqlite database".utf8).write(to: corruptDB)

        do {
            _ = try MeetingBackupService.createBackup(appSupport: appSupport, destination: archive)
            Issue.record("expected commandFailed for corrupt database")
        } catch let error as MeetingBackupError {
            if case .commandFailed = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        }

        // The existing archive must remain untouched after failure.
        #expect(try Data(contentsOf: archive) == sentinel)

        // Now fix the database and verify atomic replacement succeeds.
        try FileManager.default.removeItem(at: corruptDB)
        try runSQLite(corruptDB, sql: "CREATE TABLE t(x); INSERT INTO t VALUES (99);")
        let replaced = try MeetingBackupService.createBackup(
            appSupport: appSupport,
            destination: archive
        )
        #expect(replaced.includedDatabase)
        #expect(try Data(contentsOf: archive) != sentinel)
    }

    @Test func roundTripsCustomRecordingsDirectoryViaPaths() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let appSupport = root.appendingPathComponent("Support", isDirectory: true)
        let customRecordings = root.appendingPathComponent("CustomAudioFolder", isDirectory: true)
        let meetingDir = customRecordings.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: meetingDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        try Data("pcm".utf8).write(to: meetingDir.appendingPathComponent("mic.wav"))
        let database = appSupport.appendingPathComponent("library.sqlite")
        try runSQLite(database, sql: "CREATE TABLE t(x); INSERT INTO t VALUES (7);")

        let sourcePaths = Paths(
            appSupport: appSupport,
            recordings: customRecordings,
            models: root.appendingPathComponent("Models", isDirectory: true),
            logs: root.appendingPathComponent("Logs", isDirectory: true),
            vault: root.appendingPathComponent("Vault", isDirectory: true)
        )

        let archive = root.appendingPathComponent("custom.tar.gz")
        let created = try MeetingBackupService.createBackup(
            paths: sourcePaths, destination: archive, includeAudio: true
        )
        #expect(created.includedRecordings)
        #expect(created.includedDatabase)

        let targetPaths = Paths(
            appSupport: root.appendingPathComponent("RestoredSupport", isDirectory: true),
            recordings: root.appendingPathComponent("RelocatedRecordings", isDirectory: true),
            models: root.appendingPathComponent("Models", isDirectory: true),
            logs: root.appendingPathComponent("Logs", isDirectory: true),
            vault: root.appendingPathComponent("Vault", isDirectory: true)
        )
        let restored = try MeetingBackupService.restoreBackup(archive: archive, paths: targetPaths)
        #expect(restored.restoredRecordings)
        #expect(restored.restoredDatabase)
        #expect(FileManager.default.fileExists(
            atPath: targetPaths.recordings
                .appendingPathComponent(meetingDir.lastPathComponent)
                .appendingPathComponent("mic.wav").path
        ))
        #expect(try sqliteValue(targetPaths.libraryDatabase) == "7")
    }

    @Test func rejectsPathTraversalAndEscapingSymlinksInTarArchive() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let targetAppSupport = root.appendingPathComponent("Target", isDirectory: true)

        // 1. Path traversal entry (`../escaped.txt`).
        let traversalArchive = root.appendingPathComponent("traversal.tar.gz")
        try makeMaliciousTar(
            at: traversalArchive,
            pythonSnippet: """
                info = tarfile.TarInfo(name="../escaped.txt")
                data = b"pwn"
                info.size = len(data)
                tf.addfile(info, io.BytesIO(data))
                """
        )
        expectInvalidArchive {
            _ = try MeetingBackupService.restoreBackup(
                archive: traversalArchive,
                appSupport: targetAppSupport
            )
        }

        // 2. Absolute path entry (`/tmp/abs-evil.txt`).
        let absoluteArchive = root.appendingPathComponent("absolute.tar.gz")
        try makeMaliciousTar(
            at: absoluteArchive,
            pythonSnippet: """
                info = tarfile.TarInfo(name="/tmp/abs-evil.txt")
                data = b"pwn"
                info.size = len(data)
                tf.addfile(info, io.BytesIO(data))
                """
        )
        expectInvalidArchive {
            _ = try MeetingBackupService.restoreBackup(
                archive: absoluteArchive,
                appSupport: targetAppSupport
            )
        }

        // 3. Symlink pointing outside staging root (`Recordings/escape -> ../../outside`).
        let symlinkArchive = root.appendingPathComponent("symlink.tar.gz")
        try makeMaliciousTar(
            at: symlinkArchive,
            pythonSnippet: """
                d = tarfile.TarInfo(name="Recordings")
                d.type = tarfile.DIRTYPE
                tf.addfile(d)
                link = tarfile.TarInfo(name="Recordings/escape")
                link.type = tarfile.SYMTYPE
                link.linkname = "../../outside"
                tf.addfile(link)
                """
        )
        expectInvalidArchive {
            _ = try MeetingBackupService.restoreBackup(
                archive: symlinkArchive,
                appSupport: targetAppSupport
            )
        }
    }

    @Test func refusesRestoreWhileMeetingLibraryIsOpen() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let appSupport = root.appendingPathComponent("AppSupport", isDirectory: true)
        let dbURL = appSupport.appendingPathComponent("library.sqlite")
        let library = try MeetingLibrary(databaseURL: dbURL)

        let archive = root.appendingPathComponent("live.tar.gz")
        _ = try MeetingBackupService.createBackup(appSupport: appSupport, destination: archive)

        do {
            _ = try MeetingBackupService.restoreBackup(archive: archive, appSupport: appSupport)
            Issue.record("expected restoreFailed while MeetingLibrary is open")
        } catch let error as MeetingBackupError {
            if case .restoreFailed = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        }

        try library.close()
        let restored = try MeetingBackupService.restoreBackup(
            archive: archive,
            appSupport: appSupport
        )
        #expect(restored.restoredDatabase)
    }

    @Test func rejectsEmptyAppSupport() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let appSupport = root.appendingPathComponent("AppSupport", isDirectory: true)
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)

        do {
            _ = try MeetingBackupService.createBackup(
                appSupport: appSupport,
                destination: root.appendingPathComponent("backup.tar.gz")
            )
            Issue.record("expected nothingToBackup")
        } catch let error as MeetingBackupError {
            if case .nothingToBackup = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test func rejectsMissingArchive() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let appSupport = root.appendingPathComponent("AppSupport", isDirectory: true)

        expectInvalidArchive {
            _ = try MeetingBackupService.restoreBackup(
                archive: root.appendingPathComponent("missing.tar.gz"),
                appSupport: appSupport
            )
        }
    }

    private func expectInvalidArchive(_ body: () throws -> Void) {
        do {
            try body()
            Issue.record("expected invalidArchive")
        } catch let error as MeetingBackupError {
            if case .invalidArchive = error {
                // expected
            } else {
                Issue.record("unexpected error: \(error)")
            }
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    private func makeMaliciousTar(at destination: URL, pythonSnippet: String) throws {
        let script = """
            import io, sys, tarfile
            with tarfile.open(sys.argv[1], "w:gz") as tf:
            \(pythonSnippet.split(separator: "\n").map { "    \($0)" }.joined(separator: "\n"))
            """
        let result = ProcessRunner.runSync(
            executable: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: ["-c", script, destination.path],
            timeout: 10
        )
        #expect(result.succeeded, "python3 tar creation failed: \(result.combinedOutput)")
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryBackupTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func runSQLite(_ url: URL, sql: String) throws {
        let result = ProcessRunner.runSync(
            executable: URL(fileURLWithPath: "/usr/bin/sqlite3"),
            arguments: [url.path, sql],
            timeout: 10
        )
        #expect(result.succeeded)
    }

    private func sqliteValue(_ url: URL) throws -> String {
        let result = ProcessRunner.runSync(
            executable: URL(fileURLWithPath: "/usr/bin/sqlite3"),
            arguments: [url.path, "SELECT x FROM t;"],
            timeout: 10
        )
        #expect(result.succeeded)
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
