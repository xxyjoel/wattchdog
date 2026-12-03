import Darwin

/// Per-process counters from `proc_pid_rusage(RUSAGE_INFO_V6)`. Only readable for processes
/// owned by the same user; others return EPERM and yield nil.
public struct ProcessUsage: Sendable, Equatable {
    public var pid: pid_t
    public var startAbsTime: UInt64
    public var cpuTicks: UInt64
    public var idleWakeups: UInt64
    public var interruptWakeups: UInt64
    public var physFootprint: UInt64
    public var diskBytesRead: UInt64
    public var diskBytesWritten: UInt64
    public var energyNj: UInt64
    public var billedEnergy: UInt64

    /// (pid, start time) identifies a process across pid reuse.
    public var identity: String { "\(pid)@\(startAbsTime)" }
}

public struct ProcessRates: Sendable, Equatable {
    public var cpuCores: Double
    public var idleWakeupsPerSecond: Double
    public var watts: Double
    public var physFootprint: UInt64

    public static func between(_ a: ProcessUsage, _ b: ProcessUsage, seconds: Double) -> ProcessRates? {
        guard a.identity == b.identity else { return nil }
        let dt = max(seconds, 1e-6)
        return ProcessRates(
            cpuCores: MachTime.seconds(ticks: counterDelta(a.cpuTicks, b.cpuTicks)) / dt,
            idleWakeupsPerSecond: Double(counterDelta(a.idleWakeups, b.idleWakeups)) / dt,
            watts: Double(counterDelta(a.energyNj, b.energyNj)) / dt / 1e9,
            physFootprint: b.physFootprint
        )
    }
}

public enum RusageCollector {
    public static func sample(pid: pid_t) -> ProcessUsage? {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        guard result == 0 else { return nil }
        return ProcessUsage(
            pid: pid,
            startAbsTime: info.ri_proc_start_abstime,
            cpuTicks: info.ri_user_time + info.ri_system_time,
            idleWakeups: info.ri_pkg_idle_wkups,
            interruptWakeups: info.ri_interrupt_wkups,
            physFootprint: info.ri_phys_footprint,
            diskBytesRead: info.ri_diskio_bytesread,
            diskBytesWritten: info.ri_diskio_byteswritten,
            energyNj: info.ri_energy_nj,
            billedEnergy: info.ri_billed_energy
        )
    }
}
