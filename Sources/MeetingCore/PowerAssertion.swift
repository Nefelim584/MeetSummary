import Foundation
import IOKit.pwr_mgt

/// Prevents idle system sleep while a recording is active.
public final class PowerAssertion: @unchecked Sendable {
    private let lock = NSLock()
    private var assertionID: IOPMAssertionID = 0
    private var active = false

    public init() {}

    deinit {
        end()
    }

    public func begin() {
        lock.lock()
        defer { lock.unlock() }
        guard !active else { return }

        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypeNoIdleSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "MeetSummary recording" as CFString,
            &id
        )
        if result == kIOReturnSuccess {
            assertionID = id
            active = true
        } else {
            Log.warn(.capture, "could not create idle-sleep assertion (status \(result))")
        }
    }

    public func end() {
        lock.lock()
        defer { lock.unlock() }
        guard active else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
        active = false
    }
}
