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
        #expect(FileManager.default.fileExists(
            atPath: meetingDirectory.appendingPathComponent("mic.wav").path
        ))
        #expect(try sqliteValue(database) == "42")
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

        do {
            _ = try MeetingBackupService.restoreBackup(
                archive: root.appendingPathComponent("missing.tar.gz"),
                appSupport: appSupport
            )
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

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryBackupTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func runSQLite(_ url: URL, sql: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [url.path, sql]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    private func sqliteValue(_ url: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [url.path, "SELECT x FROM t;"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
