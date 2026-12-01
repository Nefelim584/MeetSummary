import Darwin
import Foundation

public enum HostTime {
    /// Absolute host time in the mach timebase, matching `AudioTimeStamp.mHostTime`
    /// and `AVAudioTime.hostTime`.
    public static func now() -> UInt64 {
        mach_absolute_time()
    }

    public static func seconds(fromTicks ticks: UInt64) -> Double {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        guard info.denom != 0 else { return 0 }
        return Double(ticks) * Double(info.numer) / Double(info.denom) / 1_000_000_000
    }

    public static func offsetSeconds(_ hostTime: UInt64?, relativeTo earliest: UInt64?) -> Double {
        guard let hostTime, let earliest, hostTime >= earliest else { return 0 }
        return seconds(fromTicks: hostTime - earliest)
    }
}
