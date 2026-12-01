import Foundation
import MeetingCore
import Testing

@Suite("CLI JSON")
struct CLIJSONTests {
    @Test func versionInfoEncodesExpectedKeys() throws {
        let data = try CLIJSON.encode(VersionInfo.current)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(object["name"] as? String == AppInfo.name)
        #expect(object["version"] as? String == AppInfo.version)
        #expect(object["build"] as? String == AppInfo.build)
        #expect(object["bundle_identifier"] as? String == AppInfo.bundleIdentifier)
        #expect(object["minimum_system_version"] as? String == "15.0.0")
        #expect(String(decoding: data, as: UTF8.self).contains("\n"))
    }

    @Test func doctorReportRoundTrips() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let check = DoctorCheck(
            id: "test",
            title: "Test check",
            status: .pass,
            detail: "all good"
        )
        let report = DoctorReport(
            app: AppInfo.name,
            version: AppInfo.version,
            generatedAt: date,
            platform: "macOS",
            checks: [check],
            summary: DoctorSummary(checks: [check])
        )

        let data = try CLIJSON.encode(report)
        let raw = try JSONSerialization.jsonObject(with: data)
        let object = try #require(raw as? [String: Any])
        #expect(object["generated_at"] as? String == "2023-11-14T22:13:20Z")
        #expect(object["platform"] as? String == "macOS")
        let checks = try #require(object["checks"] as? [[String: Any]])
        #expect(checks.first?["status"] as? String == "pass")

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        #expect(try decoder.decode(DoctorReport.self, from: data) == report)
    }

    @Test func llmCheckReportUsesExpectedKeys() throws {
        let report = LLMCheckReport(
            url: "http://127.0.0.1:8090/v1/models",
            running: true,
            models: ["test-model"],
            startedByCLI: true,
            response: "ok",
            elapsedSeconds: 1.2,
            completionTokens: 3,
            tokensPerSecond: 2.5,
            error: nil
        )

        let data = try CLIJSON.encode(report)
        let raw = try JSONSerialization.jsonObject(with: data)
        let object = try #require(raw as? [String: Any])
        #expect(object["started_by_cli"] as? Bool == true)
        #expect(object["tokens_per_second"] as? Double == 2.5)
        #expect(object["completion_tokens"] as? Int == 3)
        #expect(object["response"] as? String == "ok")
        #expect(object["error"] == nil)
    }
}
