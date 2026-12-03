import Darwin

/// Cumulative CPU ticks across all cores, from `host_statistics(HOST_CPU_LOAD_INFO)`.
public struct CPUTicks: Sendable, Equatable {
    public var user: UInt32
    public var system: UInt32
    public var idle: UInt32
    public var nice: UInt32

    public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }
}

/// Share of all CPU time between two samples, each 0...1. Like Activity Monitor's CPU Load graph,
/// `user` includes niced processes.
public struct CPULoad: Sendable, Equatable {
    public var user: Double
    public var system: Double

    public var total: Double { user + system }

    public init(user: Double, system: Double) {
        self.user = user
        self.system = system
    }

    /// The counters are 32-bit and wrap, so deltas use wrapping subtraction.
    public static func between(_ before: CPUTicks, _ after: CPUTicks) -> CPULoad? {
        let user = Double(after.user &- before.user) + Double(after.nice &- before.nice)
        let system = Double(after.system &- before.system)
        let total = user + system + Double(after.idle &- before.idle)
        guard total > 0 else { return nil }
        return CPULoad(user: user / total, system: system / total)
    }
}

/// Memory pressure as macOS reports it.
public struct MemoryPressure: Sendable, Equatable {
    /// 100 − `kern.memorystatus_level`, the share of memory not readily available (0...100).
    public var percent: Double
    /// `kern.memorystatus_vm_pressure_level`: 1 normal, 2 warn, 4 critical.
    public var level: Int

    public init(percent: Double, level: Int) {
        self.percent = percent
        self.level = level
    }

    public var levelName: String {
        switch level {
        case 1: "normal"
        case 2: "warn"
        case 4: "critical"
        default: "unknown"
        }
    }
}

public enum LoadCollector {
    private static let host = mach_host_self()

    public static func cpuTicks() -> CPUTicks? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let ticks = info.cpu_ticks // indexed by CPU_STATE_USER, _SYSTEM, _IDLE, _NICE
        return CPUTicks(user: ticks.0, system: ticks.1, idle: ticks.2, nice: ticks.3)
    }

    public static func memoryPressure() -> MemoryPressure? {
        var available: Int32 = 0
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_level", &available, &size, nil, 0) == 0 else { return nil }
        size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return nil }
        return MemoryPressure(percent: Double(100 - min(max(available, 0), 100)), level: Int(level))
    }
}
