import MeetingCore
import Testing

@Suite("Host time")
struct HostTimeTests {
    @Test func convertsTicksAndOffsets() {
        #expect(HostTime.seconds(fromTicks: 0) == 0)
        #expect(HostTime.seconds(fromTicks: 1) > 0)
        #expect(HostTime.now() > 0)

        #expect(HostTime.offsetSeconds(nil, relativeTo: 100) == 0)
        #expect(HostTime.offsetSeconds(100, relativeTo: nil) == 0)
        #expect(HostTime.offsetSeconds(100, relativeTo: 100) == 0)
        #expect(HostTime.offsetSeconds(99, relativeTo: 100) == 0)
        #expect(
            HostTime.offsetSeconds(1_000_000, relativeTo: 0)
                == HostTime.seconds(fromTicks: 1_000_000)
        )
    }
}
