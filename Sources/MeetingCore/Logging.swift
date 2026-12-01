import Foundation
import os

public enum LogLevel: String, Sendable {
    case debug
    case info
    case warn
    case error
}

public enum LogCategory: String, Sendable {
    case app
    case cli
    case capture
    case asr
    case diarization
    case llm
    case store
    case doctor
}

/// Small logging facade. Never pass transcript text to this API: transcript content
/// must not reach os_log or the rotating file log.
public enum Log {
    public static let subsystem = "com.nefelim584.MeetSummary"

    public static func debug(_ category: LogCategory, _ message: String) {
        write(level: .debug, category: category, message: message)
    }

    public static func info(_ category: LogCategory, _ message: String) {
        write(level: .info, category: category, message: message)
    }

    public static func warn(_ category: LogCategory, _ message: String) {
        write(level: .warn, category: category, message: message)
    }

    public static func error(_ category: LogCategory, _ message: String) {
        write(level: .error, category: category, message: message)
    }

    private static func write(level: LogLevel, category: LogCategory, message: String) {
        RotatingFileLog.shared.append(level: level, category: category, message: message)

        let logger = Logger(subsystem: subsystem, category: category.rawValue)
        switch level {
        case .debug:
            logger.debug("\(message, privacy: .public)")
        case .info:
            logger.info("\(message, privacy: .public)")
        case .warn:
            logger.warning("\(message, privacy: .public)")
        case .error:
            logger.error("\(message, privacy: .public)")
        }
    }
}

public enum Logging {
    public static func bootstrap(paths: Paths) {
        RotatingFileLog.shared.configure(directory: paths.logs)
        Log.info(.app, "MeetSummary \(AppInfo.version) (\(AppInfo.build)) started")
    }
}

public final class RotatingFileLog: @unchecked Sendable {
    public static let shared = RotatingFileLog()

    private let lock = NSLock()
    private var directory: URL?
    private var maxBytes = 5 * 1024 * 1024
    private var maxFiles = 5
    private let baseName = "meet.log"

    private init() {}

    public func configure(directory: URL, maxBytes: Int = 5 * 1024 * 1024, maxFiles: Int = 5) {
        lock.lock()
        defer { lock.unlock() }
        self.directory = directory
        self.maxBytes = max(1024, maxBytes)
        self.maxFiles = max(2, maxFiles)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func append(
        level: LogLevel,
        category: LogCategory,
        message: String,
        date: Date = Date()
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard let directory else { return }

        let sanitized = message
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
        let line = "\(Self.timestamp(date)) \(level.rawValue.uppercased()) [\(category.rawValue)] \(sanitized)\n"
        guard let data = line.data(using: .utf8) else { return }

        let fileURL = directory.appendingPathComponent(baseName)
        rotateIfNeeded(at: fileURL, appending: data.count)

        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: fileURL.path) {
            fileManager.createFile(atPath: fileURL.path, contents: nil)
        }
        guard let handle = FileHandle(forWritingAtPath: fileURL.path) else { return }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            // Logging must never take down the app.
        }
    }

    private func rotateIfNeeded(at fileURL: URL, appending bytes: Int) {
        let fileManager = FileManager.default
        let attributes = try? fileManager.attributesOfItem(atPath: fileURL.path)
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0, size + bytes > maxBytes else { return }

        try? fileManager.removeItem(at: fileURL.appendingPathExtension("\(maxFiles)"))
        for index in stride(from: maxFiles - 1, through: 1, by: -1) {
            let source = fileURL.appendingPathExtension("\(index)")
            let destination = fileURL.appendingPathExtension("\(index + 1)")
            try? fileManager.moveItem(at: source, to: destination)
        }
        try? fileManager.moveItem(at: fileURL, to: fileURL.appendingPathExtension("1"))
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}
