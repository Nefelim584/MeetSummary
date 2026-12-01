import Testing
@testable import MeetingCore

@Test func appIdentityIsStable() {
    #expect(AppInfo.name == "MeetSummary")
    #expect(!AppInfo.version.isEmpty)
    #expect(AppInfo.bundleIdentifier == "com.nefelim584.MeetSummary")
}
