import Foundation

public struct SystemSample: Sendable, Equatable {
    /// `kern.memorystatus_vm_pressure_level`: 1 normal, 2 warn, 4 critical.
    public var memoryPressureLevel: Int
    public var swapUsedBytes: UInt64
    public var swapTotalBytes: UInt64
    public var thermalState: ProcessInfo.ThermalState
    public var loadAverage1m: Double
    public var logicalCPUs: Int
    public var uptimeSeconds: Double

    public var memoryPressureName: String {
        switch memoryPressureLevel {
        case 1: "normal"
        case 2: "warn"
        case 4: "critical"
        default: "unknown(\(memoryPressureLevel))"
        }
    }

    public var thermalStateName: String {
        switch thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}

public enum SystemCollector {
    public static func sample() -> SystemSample {
        var pressure: Int32 = 0
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &size, nil, 0)

        var swap = xsw_usage()
        size = MemoryLayout<xsw_usage>.size
        sysctlbyname("vm.swapusage", &swap, &size, nil, 0)

        var load = [Double](repeating: 0, count: 3)
        getloadavg(&load, 3)

        var boot = timeval()
        size = MemoryLayout<timeval>.size
        sysctlbyname("kern.boottime", &boot, &size, nil, 0)
        let uptime = Date().timeIntervalSince1970 - (Double(boot.tv_sec) + Double(boot.tv_usec) / 1e6)

        return SystemSample(
            memoryPressureLevel: Int(pressure),
            swapUsedBytes: swap.xsu_used,
            swapTotalBytes: swap.xsu_total,
            thermalState: ProcessInfo.processInfo.thermalState,
            loadAverage1m: load[0],
            logicalCPUs: ProcessInfo.processInfo.activeProcessorCount,
            uptimeSeconds: uptime
        )
    }
}
