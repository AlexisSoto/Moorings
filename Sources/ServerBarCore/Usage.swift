import Darwin
import Foundation

/// What a server and all its child processes consume.
public struct Usage: Hashable, Sendable {
    /// Bytes, as Activity Monitor counts them.
    public var memory: UInt64 = 0
    /// Seconds of processor time since the processes started: the load is the difference between two readings.
    public var cpuTime: Double = 0

    public static func read(_ tree: [Proc]) -> Usage {
        tree.reduce(into: Usage()) { total, proc in
            var info = rusage_info_v4()
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(proc.pid, RUSAGE_INFO_V4, $0) }
            }
            guard status == 0 else { return }
            total.memory += info.ri_phys_footprint
            total.cpuTime += Double(info.ri_user_time + info.ri_system_time) * secondsPerTick
        }
    }

    /// The kernel counts in Mach ticks, which are not nanoseconds on Apple silicon.
    private static let secondsPerTick: Double = {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return Double(base.numer) / Double(base.denom) / 1e9
    }()
}
