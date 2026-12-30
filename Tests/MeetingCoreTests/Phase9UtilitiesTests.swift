import Foundation
@testable import MeetingCore
import Testing

@Suite("Phase 9 utilities, logging, and AppInfo")
struct Phase9UtilitiesTests {
    @Test func formatTimestampAndDurationCoverSubHourAndMultiHour() {
        #expect(Format.timestamp(-5) == "00:00:00")
        #expect(Format.timestamp(0) == "00:00:00")
        #expect(Format.timestamp(65.9) == "00:01:05")
        #expect(Format.timestamp(3_661.9) == "01:01:01")
        #expect(Format.timestamp(36_000) == "10:00:00")

        #expect(Format.duration(-10) == "00:00")
        #expect(Format.duration(0) == "00:00")
        #expect(Format.duration(59.4) == "00:59")
        #expect(Format.duration(59.6) == "01:00")
        #expect(Format.duration(3_599.4) == "59:59")
        #expect(Format.duration(3_599.6) == "01:00:00")
        #expect(Format.duration(3_661) == "01:01:01")
        #expect(Format.duration(7_325) == "02:02:05")

        #expect(Format.elapsed(-3) == "00:00")
        #expect(Format.elapsed(59.9) == "00:59")
        #expect(Format.elapsed(3_599.9) == "59:59")
        #expect(Format.elapsed(3_600) == "01:00:00")
        #expect(Format.elapsed(3_661.9) == "01:01:01")
    }

    @Test func rotatingFileLogKeepsPersistentHandleAndRotates() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryLogTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let log = RotatingFileLog(directory: dir, maxBytes: 1_024, maxFiles: 3)
        let fixedDate = Date(timeIntervalSince1970: 1_735_560_000)

        // Write enough lines (~130 bytes each) to trigger multiple rotations.
        let payload = String(repeating: "x", count: 80)
        for i in 0..<25 {
            log.append(
                level: .info,
                category: .app,
                message: "entry-\(i)-\(payload)",
                date: fixedDate
            )
        }
        log.append(level: .warn, category: .capture, message: "line1\nline2\rline3", date: fixedDate)
        log.close()

        let base = dir.appendingPathComponent("meet.log")
        let rotated1 = dir.appendingPathComponent("meet.log.1")
        let rotated2 = dir.appendingPathComponent("meet.log.2")
        let rotated4 = dir.appendingPathComponent("meet.log.4")

        #expect(FileManager.default.fileExists(atPath: base.path))
        #expect(FileManager.default.fileExists(atPath: rotated1.path))
        #expect(FileManager.default.fileExists(atPath: rotated2.path))
        #expect(!FileManager.default.fileExists(atPath: rotated4.path))

        let activeText = try String(contentsOf: base, encoding: .utf8)
        #expect(activeText.contains("WARN [capture] line1\\nline2\\rline3"))

        // Reopen on the same directory and verify existing size tracking still triggers rotation.
        let reopened = RotatingFileLog(directory: dir, maxBytes: 1_024, maxFiles: 3)
        reopened.append(level: .error, category: .store, message: "after-reopen", date: fixedDate)
        reopened.close()

        let updatedText = try String(contentsOf: base, encoding: .utf8)
        #expect(updatedText.contains("ERROR [store] after-reopen"))
    }

    @Test func appInfoReadsBundleMetadataWithFallback() throws {
        #expect(
            AppInfo.version(from: ["CFBundleShortVersionString": "2.4.1"]) == "2.4.1"
        )
        #expect(
            AppInfo.build(from: ["CFBundleVersion": "42"]) == "42"
        )
        #expect(AppInfo.version(from: nil) == AppInfo.fallbackVersion)
        #expect(AppInfo.build(from: nil) == AppInfo.fallbackBuild)
        #expect(AppInfo.version(from: ["CFBundleShortVersionString": "   "]) == AppInfo.fallbackVersion)
        #expect(AppInfo.build(from: ["CFBundleVersion": ""]) == AppInfo.fallbackBuild)

        // Verify Bundle-backed lookup against a synthetic .bundle with Info.plist.
        let bundleURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryInfoTest-\(UUID().uuidString).bundle", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: bundleURL) }
        let contentsURL = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.nefelim584.MeetSummary.test",
            "CFBundleShortVersionString": "3.1.0",
            "CFBundleVersion": "99",
        ]
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        )
        try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))

        let bundle = try #require(Bundle(url: bundleURL))
        #expect(AppInfo.version(in: bundle) == "3.1.0")
        #expect(AppInfo.build(in: bundle) == "99")
    }
}
