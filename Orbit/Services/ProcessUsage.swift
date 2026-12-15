import Darwin
import Foundation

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

extension ProcessUsage {
    /// A process of Apple's virtualization service, which runs each Apple-engine machine
    /// outside Orbit.
    struct VirtualizationService: Equatable {
        let pid: pid_t
        let started: Date
    }

    static let virtualizationServiceName = "com.apple.Virtualization.VirtualMachine"

    /// The virtualization service processes of this user. Includes other apps' machines.
    static func virtualizationServices() -> [VirtualizationService] {
        let capacity = Int(proc_listallpids(nil, 0))
        guard capacity > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: capacity + 32)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        guard count > 0 else { return [] }
        var found: [VirtualizationService] = []
        for pid in pids.prefix(count) where pid > 0 {
            var name = [CChar](repeating: 0, count: 256)
            guard proc_name(pid, &name, UInt32(name.count)) > 0, String(cString: name).hasPrefix(virtualizationServiceName) else { continue }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { continue }
            found.append(VirtualizationService(pid: pid, started: Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec))))
        }
        return found
    }

    /// Which service process belongs to which machine. A machine's service starts moments
    /// before the machine reports running, so each takes the unclaimed service that started
    /// closest to its own start (within `tolerance`); machines with no match get none.
    static func match(starts: [(id: UUID, startedAt: Date)], to services: [VirtualizationService], tolerance: TimeInterval = 20) -> [UUID: pid_t] {
        var free = services
        var result: [UUID: pid_t] = [:]
        // earliest first, so one service isn't claimed by a later machine that happens to be close
        for machine in starts.sorted(by: { $0.startedAt < $1.startedAt }) {
            guard let best = free.min(by: { abs($0.started.timeIntervalSince(machine.startedAt)) < abs($1.started.timeIntervalSince(machine.startedAt)) }),
                  abs(best.started.timeIntervalSince(machine.startedAt)) <= tolerance else { continue }
            result[machine.id] = best.pid
            free.removeAll { $0.pid == best.pid }
        }
        return result
    }
}
