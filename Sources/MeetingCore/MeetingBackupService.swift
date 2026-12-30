import Foundation
import GRDB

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
    private static let tarExecutable = URL(fileURLWithPath: "/usr/bin/tar")
    private static let tarTimeout: TimeInterval = 300

    public static func createBackup(
        paths: Paths,
        destination: URL,
        includeAudio: Bool = false,
        fileManager: FileManager = .default
    ) throws -> MeetingBackupResult {
        try createBackup(
            recordingsDirectory: paths.recordings,
            databaseURL: paths.libraryDatabase,
            destination: destination,
            includeAudio: includeAudio,
            fileManager: fileManager
        )
    }

    public static func createBackup(
        appSupport: URL,
        destination: URL,
        includeAudio: Bool = false,
        fileManager: FileManager = .default
    ) throws -> MeetingBackupResult {
        try createBackup(
            recordingsDirectory: appSupport.appendingPathComponent("Recordings", isDirectory: true),
            databaseURL: appSupport.appendingPathComponent("library.sqlite", isDirectory: false),
            destination: destination,
            includeAudio: includeAudio,
            fileManager: fileManager
        )
    }

    public static func createBackup(
        recordingsDirectory: URL,
        databaseURL: URL,
        destination: URL,
        includeAudio: Bool = false,
        fileManager: FileManager = .default
    ) throws -> MeetingBackupResult {
        let hasRecordings = fileManager.fileExists(atPath: recordingsDirectory.path)
        let hasDatabase = fileManager.fileExists(atPath: databaseURL.path)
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
            do {
                let sourceDB = try DatabaseQueue(path: databaseURL.path)
                let destinationDB = try DatabaseQueue(path: copy.path)
                try sourceDB.backup(to: destinationDB)
                try destinationDB.close()
                try sourceDB.close()
            } catch {
                throw MeetingBackupError.commandFailed(
                    "SQLite backup failed: \(error.localizedDescription)"
                )
            }
            archivedDatabase = copy
        }

        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let temporaryArchive = destination
            .deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        try? fileManager.removeItem(at: temporaryArchive)
        defer { try? fileManager.removeItem(at: temporaryArchive) }

        var arguments = ["-czf", temporaryArchive.path]
        if hasRecordings {
            if !includeAudio {
                arguments.append("--exclude=*.[wW][aA][vV]")
            }
            if recordingsDirectory.lastPathComponent == "Recordings" {
                arguments += [
                    "-C",
                    recordingsDirectory.deletingLastPathComponent().path,
                    "Recordings",
                ]
            } else {
                // Stage a top-level symlink so custom recordings directory names still archive
                // under `Recordings/` without copying audio files. `-H` follows only the
                // command-line operand symlink, not nested symlinks.
                let linkURL = temporaryDirectory.appendingPathComponent("Recordings")
                try fileManager.createSymbolicLink(
                    at: linkURL,
                    withDestinationURL: recordingsDirectory.standardizedFileURL
                )
                arguments.insert("-H", at: 0)
                arguments += ["-C", temporaryDirectory.path, "Recordings"]
            }
        }
        if let archivedDatabase {
            arguments += ["-C", temporaryDirectory.path, archivedDatabase.lastPathComponent]
        }

        try runTar(arguments)

        do {
            if fileManager.fileExists(atPath: destination.path) {
                _ = try fileManager.replaceItemAt(destination, withItemAt: temporaryArchive)
            } else {
                try fileManager.moveItem(at: temporaryArchive, to: destination)
            }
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

    /// Restores recordings and/or `library.sqlite` from a backup archive.
    /// Any live `MeetingLibrary` pointing at `paths.libraryDatabase` must be closed before calling
    /// this method; otherwise restoration refuses to overwrite the open database.
    public static func restoreBackup(
        archive: URL,
        paths: Paths,
        fileManager: FileManager = .default
    ) throws -> MeetingRestoreResult {
        try restoreBackup(
            archive: archive,
            recordingsDirectory: paths.recordings,
            databaseURL: paths.libraryDatabase,
            fileManager: fileManager
        )
    }

    /// Restores recordings and/or `library.sqlite` under `appSupport`.
    /// Any live `MeetingLibrary` pointing at `appSupport/library.sqlite` must be closed first.
    public static func restoreBackup(
        archive: URL,
        appSupport: URL,
        fileManager: FileManager = .default
    ) throws -> MeetingRestoreResult {
        try restoreBackup(
            archive: archive,
            recordingsDirectory: appSupport.appendingPathComponent("Recordings", isDirectory: true),
            databaseURL: appSupport.appendingPathComponent("library.sqlite", isDirectory: false),
            fileManager: fileManager
        )
    }

    /// Restores recordings and/or `library.sqlite` to explicit target locations.
    /// Refuses to proceed if an in-process `MeetingLibrary` still holds `databaseURL` open.
    public static func restoreBackup(
        archive: URL,
        recordingsDirectory: URL,
        databaseURL: URL,
        fileManager: FileManager = .default
    ) throws -> MeetingRestoreResult {
        guard fileManager.fileExists(atPath: archive.path) else {
            throw MeetingBackupError.invalidArchive("file does not exist: \(archive.path)")
        }

        if MeetingLibrary.hasActiveConnection(at: databaseURL) {
            throw MeetingBackupError.restoreFailed(
                "Cannot restore while the meeting library database is open in this process. "
                    + "Close MeetingLibrary first."
            )
        }

        let temporaryDirectory = fileManager.temporaryDirectory.appendingPathComponent(
            "MeetSummaryRestore-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: temporaryDirectory) }

        try validateArchiveEntries(archive: archive)
        try runTar(["-xzf", archive.path, "-C", temporaryDirectory.path])
        try validateExtractedSymlinks(in: temporaryDirectory, fileManager: fileManager)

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

        let recordingsParent = recordingsDirectory.deletingLastPathComponent()
        let databaseParent = databaseURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: recordingsParent, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: databaseParent, withIntermediateDirectories: true)

        let backupToken = UUID().uuidString
        let oldRecordingsURL = recordingsParent.appendingPathComponent(
            ".restore-old-recordings-\(backupToken)",
            isDirectory: true
        )
        let oldDatabaseDir = databaseParent.appendingPathComponent(
            ".restore-old-db-\(backupToken)",
            isDirectory: true
        )
        if hasDatabase {
            try fileManager.createDirectory(at: oldDatabaseDir, withIntermediateDirectories: true)
        }

        let databaseFileName = databaseURL.lastPathComponent

        var movedRecordings = false
        var movedDatabase = false
        var installedRecordings = false

        do {
            if hasRecordings, fileManager.fileExists(atPath: recordingsDirectory.path) {
                try fileManager.moveItem(at: recordingsDirectory, to: oldRecordingsURL)
                movedRecordings = true
            }
            if hasDatabase, fileManager.fileExists(atPath: databaseURL.path) {
                try fileManager.moveItem(
                    at: databaseURL,
                    to: oldDatabaseDir.appendingPathComponent(databaseFileName)
                )
                movedDatabase = true
                for suffix in ["-wal", "-shm"] {
                    let url = databaseParent.appendingPathComponent("\(databaseFileName)\(suffix)")
                    if fileManager.fileExists(atPath: url.path) {
                        try fileManager.moveItem(
                            at: url,
                            to: oldDatabaseDir.appendingPathComponent("\(databaseFileName)\(suffix)")
                        )
                    }
                }
            }

            if hasRecordings {
                try fileManager.moveItem(at: restoredRecordings, to: recordingsDirectory)
                installedRecordings = true
            }
            if hasDatabase {
                try fileManager.moveItem(at: restoredDatabase, to: databaseURL)
            }
        } catch {
            if installedRecordings {
                try? fileManager.removeItem(at: recordingsDirectory)
            }
            if movedRecordings {
                try? fileManager.moveItem(at: oldRecordingsURL, to: recordingsDirectory)
            }
            if movedDatabase {
                try? fileManager.moveItem(
                    at: oldDatabaseDir.appendingPathComponent(databaseFileName),
                    to: databaseURL
                )
                for suffix in ["-wal", "-shm"] {
                    let old = oldDatabaseDir.appendingPathComponent("\(databaseFileName)\(suffix)")
                    if fileManager.fileExists(atPath: old.path) {
                        try? fileManager.moveItem(
                            at: old,
                            to: databaseParent.appendingPathComponent("\(databaseFileName)\(suffix)")
                        )
                    }
                }
            }
            try? fileManager.removeItem(at: oldRecordingsURL)
            try? fileManager.removeItem(at: oldDatabaseDir)
            throw MeetingBackupError.restoreFailed(error.localizedDescription)
        }

        try? fileManager.removeItem(at: oldRecordingsURL)
        try? fileManager.removeItem(at: oldDatabaseDir)
        return MeetingRestoreResult(
            restoredRecordings: hasRecordings,
            restoredDatabase: hasDatabase
        )
    }

    /// Scans tar archive members before extraction and rejects absolute paths, `..` traversal,
    /// special device/hardlink entries, and symlinks pointing outside the staging root.
    static func validateArchiveEntries(archive: URL) throws {
        let listResult = ProcessRunner.runSync(
            executable: tarExecutable,
            arguments: ["-tzf", archive.path],
            timeout: 120,
            maxOutputBytes: 16 * 1024 * 1024
        )
        guard listResult.succeeded else {
            let message = listResult.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            throw MeetingBackupError.invalidArchive(
                message.isEmpty ? "could not list archive (exit \(listResult.exitCode))" : message
            )
        }
        guard !listResult.outputTruncated else {
            throw MeetingBackupError.invalidArchive("archive listing exceeded safety cap")
        }

        let rawEntries = listResult.stdout
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !rawEntries.isEmpty else {
            throw MeetingBackupError.invalidArchive("archive is empty")
        }

        for entry in rawEntries {
            try validateMemberPath(entry)
        }

        let verboseResult = ProcessRunner.runSync(
            executable: tarExecutable,
            arguments: ["-tvzf", archive.path],
            timeout: 120,
            maxOutputBytes: 16 * 1024 * 1024
        )
        guard verboseResult.succeeded else {
            let message = verboseResult.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            throw MeetingBackupError.invalidArchive(
                message.isEmpty ? "could not inspect archive (exit \(verboseResult.exitCode))" : message
            )
        }
        guard !verboseResult.outputTruncated else {
            throw MeetingBackupError.invalidArchive("archive metadata listing exceeded safety cap")
        }

        let verboseLines = verboseResult.stdout
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.isEmpty }

        for (index, line) in verboseLines.enumerated() {
            guard let typeChar = line.first else { continue }
            switch typeChar {
            case "-", "d":
                continue
            case "l":
                // Use the exact path from `-tzf` when indices align to avoid ambiguity with spaces.
                let entryPath = index < rawEntries.count ? rawEntries[index] : ""
                guard let arrowRange = line.range(of: " -> ", options: .backwards) else {
                    throw MeetingBackupError.invalidArchive("malformed symlink entry: \(line)")
                }
                let target = String(line[arrowRange.upperBound...])
                try validateSymlinkTarget(entryPath: entryPath, target: target)
            case "h":
                throw MeetingBackupError.invalidArchive("hardlink entries are not permitted in backups")
            default:
                throw MeetingBackupError.invalidArchive(
                    "unsupported tar entry type '\(typeChar)' in backup archive"
                )
            }
        }
    }

    private static func validateMemberPath(_ rawPath: String) throws {
        if rawPath.contains("\0") {
            throw MeetingBackupError.invalidArchive("entry contains NUL byte")
        }
        if rawPath.hasPrefix("/") {
            throw MeetingBackupError.invalidArchive("absolute path not allowed: \(rawPath)")
        }
        let components = rawPath.split(separator: "/", omittingEmptySubsequences: false)
        if components.contains("..") {
            throw MeetingBackupError.invalidArchive("path traversal not allowed: \(rawPath)")
        }
    }

    private static func validateSymlinkTarget(entryPath: String, target: String) throws {
        guard !target.isEmpty else {
            throw MeetingBackupError.invalidArchive("empty symlink target for \(entryPath)")
        }
        if target.hasPrefix("/") {
            throw MeetingBackupError.invalidArchive(
                "symlink points to absolute path: \(entryPath) -> \(target)"
            )
        }

        // Compute normalized lexical depth starting from the symlink's parent directory.
        var stack: [Substring] = []
        let entryComponents = entryPath
            .split(separator: "/", omittingEmptySubsequences: true)
            .filter { $0 != "." }
        if entryComponents.count > 1 {
            stack.append(contentsOf: entryComponents.dropLast())
        }

        for component in target.split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." {
                continue
            } else if component == ".." {
                if stack.isEmpty {
                    throw MeetingBackupError.invalidArchive(
                        "symlink escapes staging root: \(entryPath) -> \(target)"
                    )
                }
                stack.removeLast()
            } else {
                stack.append(component)
            }
        }
    }

    private static func validateExtractedSymlinks(
        in stagingDirectory: URL,
        fileManager: FileManager
    ) throws {
        let canonicalRoot = stagingDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let rootPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"

        guard let enumerator = fileManager.enumerator(
            at: stagingDirectory,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            return
        }

        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                let resolved = url.standardizedFileURL.resolvingSymlinksInPath().path
                if resolved != canonicalRoot && !resolved.hasPrefix(rootPrefix) {
                    throw MeetingBackupError.invalidArchive(
                        "extracted symlink points outside staging root: \(url.lastPathComponent)"
                    )
                }
            }
        }
    }

    private static func runTar(_ arguments: [String]) throws {
        let result = ProcessRunner.runSync(
            executable: tarExecutable,
            arguments: arguments,
            timeout: tarTimeout
        )
        guard result.succeeded else {
            if result.timedOut {
                throw MeetingBackupError.commandFailed("tar timed out after \(Int(tarTimeout))s")
            }
            let message = result.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            throw MeetingBackupError.commandFailed(
                message.isEmpty ? "exit \(result.exitCode)" : message
            )
        }
    }
}
