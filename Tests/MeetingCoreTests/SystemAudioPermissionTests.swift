import Foundation
@testable import MeetingCore
import Testing

@Suite("System audio permission SPI")
struct SystemAudioPermissionTests {
    @Test func preflightMaps32BitCIntReturnValues() {
        #expect(SystemAudioPermission.preflight(using: nil) == .unavailable)
        #expect(SystemAudioPermission.preflight(using: { _, _ in CInt(0) }) == .authorized)
        #expect(SystemAudioPermission.preflight(using: { _, _ in CInt(1) }) == .denied)
        #expect(SystemAudioPermission.preflight(using: { _, _ in CInt(2) }) == .notDetermined)
        #expect(SystemAudioPermission.preflight(using: { _, _ in CInt(-1) }) == .notDetermined)
    }

    @Test func requestSkipsSPIWhenStatusAlreadyDetermined() async {
        let spi: SystemAudioPermission.Request = { _, _, completion in
            Issue.record("TCCAccessRequest SPI must not be invoked when status is already decided")
            completion(1)
        }

        let auth = await SystemAudioPermission.request(currentStatus: .authorized, using: spi)
        let denied = await SystemAudioPermission.request(currentStatus: .denied, using: spi)
        let unavailable = await SystemAudioPermission.request(currentStatus: .unavailable, using: spi)

        #expect(auth == .authorized)
        #expect(denied == .denied)
        #expect(unavailable == .unavailable)
    }

    @Test func requestReturnsUnavailableWhenSPIMissing() async {
        let status = await SystemAudioPermission.request(
            currentStatus: .notDetermined,
            using: nil
        )
        #expect(status == .unavailable)
    }

    @Test func requestMapsCoreFoundationBooleanAndSurvivesDuplicateCallbacks() async {
        let grantedOne = await SystemAudioPermission.request(
            currentStatus: .notDetermined,
            using: { _, _, completion in
                completion(1)
                completion(0)
            }
        )
        #expect(grantedOne == .authorized)

        let grantedNonZero = await SystemAudioPermission.request(
            currentStatus: .notDetermined,
            using: { _, _, completion in
                completion(255)
            }
        )
        #expect(grantedNonZero == .authorized)

        let denied = await SystemAudioPermission.request(
            currentStatus: .notDetermined,
            using: { _, _, completion in
                completion(0)
                completion(1)
            }
        )
        #expect(denied == .denied)
    }
}

