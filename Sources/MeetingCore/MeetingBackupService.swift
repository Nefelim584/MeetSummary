import Foundation

public struct MeetingBackupResult: Sendable {
    public var archiveURL: URL
    public var includedRecordings: Bool
    public var includedDatabase: Bool
    public var byteCount: Int64?

    public init(
        archiveURL: URL,
        includedRecordings: Bool,
        includedDatabase: Bool,
        byteCount: Int64?
    ) {
        self.archiveURL = archiveURL
        self.includedRecordings = includedRecordings
        self.includedDatabase = includedDatabase
        self.byteCount = byteCount
    }
}

public struct MeetingRestoreResult: Sendable {
    public var restoredRecordings: Bool
    public var restoredDatabase: Bool

    public init(restoredRecordings: Bool, restoredDatabase: Bool) {
        self.restoredRecordings = restoredRecordings
        self.restoredDatabase = restoredDatabase
    }
}

public enum MeetingBackupError: Error, LocalizedError, Sendable {
    case nothingToBackup
    case commandFailed(String)
    case invalidArchive(String)
    case restoreFailed(String)

    public var errorDescription: String? {
        switch self {
        case .nothingToBackup:
            return "No meeting recordings or library database were found."
        case .commandFailed(let message):
            return "Backup command failed: \(message)"
        case .invalidArchive(let message):
            return "Invalid backup archive: \(message)"
        case .restoreFailed(let message):
            return "Restore failed: \(message)"
        }
    }
}

public enum MeetingBackupService {
    public static func createBackup(
        appSupport: URL,
        destination: URL,
        fileManager: FileManager = .default
    ) throws -> MeetingBackupResult {
        let recordings = appSupport.appendingPathComponent("Recordings", isDirectory: true)
        let database = appSupport.appendingPathComponent("library.sqlite", isDirectory: false)
        let hasRecordings = fileManager.fileExists(atPath: recordings.path)
        let hasDatabase = fileManager.fileExists(atPath: database.path)
        guard hasRecordings || hasDatabase else {
            throw MeetingBackupError.nothingToBackup
        }

        let temporaryDirectory = fileManager.temporaryDirectory.appendingPathComponent(
            "MeetSummaryBackup-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: temporaryDirectory) }

        var archivedDatabase: URL?
        if hasDatabase {
            let copy = temporaryDirectory.appendingPathComponent("library.sqlite")
            try run(
                "/usr/bin/sqlite3",
                [database.path, ".backup '\(copy.path)'"]
            )
            archivedDatabase = copy
        }

        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let temporaryArchive = destination
            .deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).tmp")
        try? fileManager.removeItem(at: temporaryArchive)

        var arguments = ["-czf", temporaryArchive.path]
        if hasRecordings {
            arguments += ["-C", appSupport.path, "Recordings"]
        }
        if let archivedDatabase {
            arguments += ["-C", temporaryDirectory.path, archivedDatabase.lastPathComponent]
        }
        try run("/usr/bin/tar", arguments)

        try? fileManager.removeItem(at: destination)
        do {
            try fileManager.moveItem(at: temporaryArchive, to: destination)
        } catch {
            throw MeetingBackupError.commandFailed(error.localizedDescription)
        }

        let size = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            .map(Int64.init)
        return MeetingBackupResult(
            archiveURL: destination,
            includedRecordings: hasRecordings,
            includedDatabase: hasDatabase,
            byteCount: size
        )
    }

    public static func restoreBackup(
        archive: URL,
        appSupport: URL,
        fileManager: FileManager = .default
    ) throws -> MeetingRestoreResult {
        guard fileManager.fileExists(atPath: archive.path) else {
            throw MeetingBackupError.invalidArchive("file does not exist: \(archive.path)")
        }

        let temporaryDirectory = fileManager.temporaryDirectory.appendingPathComponent(
            "MeetSummaryRestore-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: temporaryDirectory) }

        try run("/usr/bin/tar", ["-xzf", archive.path, "-C", temporaryDirectory.path])

        let restoredRecordings = temporaryDirectory.appendingPathComponent(
            "Recordings",
            isDirectory: true
        )
        let restoredDatabase = temporaryDirectory.appendingPathComponent(
            "library.sqlite",
            isDirectory: false
        )
        let hasRecordings = fileManager.fileExists(atPath: restoredRecordings.path)
        let hasDatabase = fileManager.fileExists(atPath: restoredDatabase.path)
        guard hasRecordings || hasDatabase else {
            throw MeetingBackupError.invalidArchive(
                "archive has neither Recordings/ nor library.sqlite"
            )
        }

        let oldDirectory = appSupport.appendingPathComponent(
            ".restore-old-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: oldDirectory, withIntermediateDirectories: true)

        let liveRecordings = appSupport.appendingPathComponent("Recordings", isDirectory: true)
        let liveDatabase = appSupport.appendingPathComponent("library.sqlite", isDirectory: false)
        let liveWAL = appSupport.appendingPathComponent("library.sqlite-wal", isDirectory: false)
        let liveSHM = appSupport.appendingPathComponent("library.sqlite-shm", isDirectory: false)

        var movedRecordings = false
        var movedDatabase = false
        var installedRecordings = false
        var installedDatabase = false

        do {
            if hasRecordings, fileManager.fileExists(atPath: liveRecordings.path) {
                try fileManager.moveItem(
                    at: liveRecordings,
                    to: oldDirectory.appendingPathComponent("Recordings")
                )
                movedRecordings = true
            }
            if hasDatabase, fileManager.fileExists(atPath: liveDatabase.path) {
                try fileManager.moveItem(
                    at: liveDatabase,
                    to: oldDirectory.appendingPathComponent("library.sqlite")
                )
                movedDatabase = true
                for suffix in ["-wal", "-shm"] {
                    let url = appSupport.appendingPathComponent("library.sqlite\(suffix)")
                    if fileManager.fileExists(atPath: url.path) {
                        try fileManager.moveItem(
                            at: url,
                            to: oldDirectory.appendingPathComponent("library.sqlite\(suffix)")
                        )
                    }
                }
            }

            if hasRecordings {
                try fileManager.moveItem(at: restoredRecordings, to: liveRecordings)
                installedRecordings = true
            }
            if hasDatabase {
                try fileManager.moveItem(at: restoredDatabase, to: liveDatabase)
                installedDatabase = true
            }
        } catch {
            if installedRecordings {
                try? fileManager.removeItem(at: liveRecordings)
            }
            if installedDatabase {
                try? fileManager.removeItem(at: liveDatabase)
                try? fileManager.removeItem(at: liveWAL)
                try? fileManager.removeItem(at: liveSHM)
            }
            if movedRecordings {
                try? fileManager.moveItem(
                    at: oldDirectory.appendingPathComponent("Recordings"),
                    to: liveRecordings
                )
            }
            if movedDatabase {
                try? fileManager.moveItem(
                    at: oldDirectory.appendingPathComponent("library.sqlite"),
                    to: liveDatabase
                )
                for suffix in ["-wal", "-shm"] {
                    let old = oldDirectory.appendingPathComponent("library.sqlite\(suffix)")
                    if fileManager.fileExists(atPath: old.path) {
                        try? fileManager.moveItem(
                            at: old,
                            to: appSupport.appendingPathComponent("library.sqlite\(suffix)")
                        )
                    }
                }
            }
            try? fileManager.removeItem(at: oldDirectory)
            throw MeetingBackupError.restoreFailed(error.localizedDescription)
        }

        try? fileManager.removeItem(at: oldDirectory)
        return MeetingRestoreResult(
            restoredRecordings: hasRecordings,
            restoredDatabase: hasDatabase
        )
    }

    private static func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let stderr = Pipe()
        process.standardError = stderr
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            throw MeetingBackupError.commandFailed(error.localizedDescription)
        }
        guard process.terminationStatus == 0 else {
            let message = String(
                data: stderr.fileHandleForReading.readDataToEndOfFile(),
                encoding: .utf8
            ) ?? ""
            throw MeetingBackupError.commandFailed(
                message.isEmpty ? "exit \(process.terminationStatus)" : message
            )
        }
    }
}
