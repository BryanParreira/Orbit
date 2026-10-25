import Darwin

/// CPU time and memory of another process of this user, from the kernel's resource accounting.
enum ProcessUsage {
    struct Sample {
        /// User plus system time since the process started, in nanoseconds.
        let cpuNanoseconds: UInt64
        let residentBytes: Int64
    }

    static func sample(pid: pid_t) -> Sample? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        guard status == 0 else { return nil }
        // ticks are in Mach absolute time units
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let ticks = info.ri_user_time &+ info.ri_system_time
        let nanoseconds = ticks &* UInt64(timebase.numer) / UInt64(max(1, timebase.denom))
        return Sample(cpuNanoseconds: nanoseconds, residentBytes: Int64(info.ri_resident_size))
    }
}
