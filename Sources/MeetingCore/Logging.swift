import Foundation
import os

public enum LogLevel: String, Sendable {
    case debug
    case info
    case warn
    case error
}

public enum LogCategory: String, Sendable, CaseIterable {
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

    private static let loggers: [LogCategory: Logger] = Dictionary(
        uniqueKeysWithValues: LogCategory.allCases.map { category in
            (category, Logger(subsystem: subsystem, category: category.rawValue))
        }
    )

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

        let logger = loggers[category] ?? Logger(subsystem: subsystem, category: category.rawValue)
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
    private let baseName = "meet.log"
    private let dateFormatter: ISO8601DateFormatter
    private var directory: URL?
    private var maxBytes = 5 * 1024 * 1024
    private var maxFiles = 5
    private var activeHandle: FileHandle?
    private var currentSize = 0

    public init(directory: URL? = nil, maxBytes: Int = 5 * 1024 * 1024, maxFiles: Int = 5) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.dateFormatter = formatter
        if let directory {
            configure(directory: directory, maxBytes: maxBytes, maxFiles: maxFiles)
        } else {
            self.maxBytes = max(1024, maxBytes)
            self.maxFiles = max(2, maxFiles)
        }
    }

    deinit {
        closeHandleLocked()
    }

    public func configure(directory: URL, maxBytes: Int = 5 * 1024 * 1024, maxFiles: Int = 5) {
        lock.lock()
        defer { lock.unlock() }
        closeHandleLocked()
        self.directory = directory
        self.maxBytes = max(1024, maxBytes)
        self.maxFiles = max(2, maxFiles)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        closeHandleLocked()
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
        let timestamp = dateFormatter.string(from: date)
        let line = "\(timestamp) \(level.rawValue.uppercased()) [\(category.rawValue)] \(sanitized)\n"
        guard let data = line.data(using: .utf8) else { return }

        let fileURL = directory.appendingPathComponent(baseName)
        guard let handle = ensureOpenHandleLocked(at: fileURL) else { return }

        if currentSize > 0, currentSize + data.count > maxBytes {
            rotateLocked(at: fileURL)
            guard let rotatedHandle = ensureOpenHandleLocked(at: fileURL) else { return }
            writeLocked(data, to: rotatedHandle)
            return
        }

        writeLocked(data, to: handle)
    }

    private func ensureOpenHandleLocked(at fileURL: URL) -> FileHandle? {
        if let activeHandle {
            return activeHandle
        }
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: fileURL.path) {
            fileManager.createFile(atPath: fileURL.path, contents: nil)
        }
        guard let handle = FileHandle(forWritingAtPath: fileURL.path) else {
            return nil
        }
        do {
            let offset = try handle.seekToEnd()
            currentSize = Int(clamping: offset)
            activeHandle = handle
            return handle
        } catch {
            try? handle.close()
            return nil
        }
    }

    private func writeLocked(_ data: Data, to handle: FileHandle) {
        do {
            try handle.write(contentsOf: data)
            currentSize += data.count
        } catch {
            // Logging must never take down the app; drop the broken handle so the next line reopens.
            closeHandleLocked()
        }
    }

    private func rotateLocked(at fileURL: URL) {
        closeHandleLocked()
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: fileURL.appendingPathExtension("\(maxFiles)"))
        for index in stride(from: maxFiles - 1, through: 1, by: -1) {
            let source = fileURL.appendingPathExtension("\(index)")
            let destination = fileURL.appendingPathExtension("\(index + 1)")
            try? fileManager.moveItem(at: source, to: destination)
        }
        try? fileManager.moveItem(at: fileURL, to: fileURL.appendingPathExtension("1"))
    }

    private func closeHandleLocked() {
        try? activeHandle?.close()
        activeHandle = nil
        currentSize = 0
    }
}
