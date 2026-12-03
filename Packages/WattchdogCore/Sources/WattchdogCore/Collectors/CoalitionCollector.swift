import Darwin

/// Raw `struct coalition_resource_usage` from xnu `osfmk/mach/coalition.h`, read as a flat
/// UInt64 array so a kernel that returns fewer fields leaves the tail zeroed.
public struct CoalitionUsage: Sendable, Equatable {
    public static let fieldCount = 45

    enum Field: Int {
        case tasksStarted = 0, tasksExited, timeNonempty, cpuTime, interruptWakeups,
             platformIdleWakeups, bytesRead, bytesWritten, gpuTime, cpuTimeBilledToMe,
             cpuTimeBilledToOthers, energy
        case energyBilledToMe = 20, energyBilledToOthers, cpuPTime, cpuTimeEqosLength
        case cpuTimeEqos0 = 24 // 7 QoS buckets: 24...30
        case cpuInstructions = 31, cpuCycles, fsMetadataWrites, pmWrites, cpuPInstructions,
             cpuPCycles, conclaveMem, aneMachTime, aneEnergyNj, physFootprint, gpuEnergyNj,
             gpuEnergyNjBilledToMe, gpuEnergyNjBilledToOthers, swapins
    }

    public var raw: [UInt64]

    public init(raw: [UInt64]) {
        precondition(raw.count == Self.fieldCount)
        self.raw = raw
    }

    subscript(_ field: Field) -> UInt64 { raw[field.rawValue] }

    public var cpuTimeTicks: UInt64 { self[.cpuTime] }
    public var interruptWakeups: UInt64 { self[.interruptWakeups] }
    public var idleWakeups: UInt64 { self[.platformIdleWakeups] }
    public var bytesRead: UInt64 { self[.bytesRead] }
    public var bytesWritten: UInt64 { self[.bytesWritten] }
    /// Nanoseconds per the xnu header comment.
    public var gpuTimeNs: UInt64 { self[.gpuTime] }
    public var energyNj: UInt64 { self[.energy] }
    public var aneEnergyNj: UInt64 { self[.aneEnergyNj] }
    public var gpuEnergyNj: UInt64 { self[.gpuEnergyNj] }
    public var physFootprint: UInt64 { self[.physFootprint] }
    public var tasksStarted: UInt64 { self[.tasksStarted] }
    public var tasksExited: UInt64 { self[.tasksExited] }
    public var cpuTimeByQoS: ArraySlice<UInt64> { raw[24...30] }
}

/// Per-second rates between two coalition readings.
public struct CoalitionRates: Sendable, Equatable {
    public var cpuCores: Double
    public var idleWakeupsPerSecond: Double
    public var interruptWakeupsPerSecond: Double
    public var diskReadBytesPerSecond: Double
    public var diskWriteBytesPerSecond: Double
    public var gpuBusyFraction: Double
    public var watts: Double
    public var gpuWatts: Double
    public var aneWatts: Double
    public var physFootprint: UInt64
    public var tasksStarted: UInt64

    public static func between(_ a: CoalitionUsage, _ b: CoalitionUsage, seconds: Double) -> CoalitionRates {
        let dt = max(seconds, 1e-6)
        func rate(_ field: CoalitionUsage.Field) -> Double { Double(counterDelta(a[field], b[field])) / dt }
        return CoalitionRates(
            cpuCores: MachTime.seconds(ticks: counterDelta(a.cpuTimeTicks, b.cpuTimeTicks)) / dt,
            idleWakeupsPerSecond: rate(.platformIdleWakeups),
            interruptWakeupsPerSecond: rate(.interruptWakeups),
            diskReadBytesPerSecond: rate(.bytesRead),
            diskWriteBytesPerSecond: rate(.bytesWritten),
            gpuBusyFraction: rate(.gpuTime) / 1e9,
            watts: rate(.energy) / 1e9,
            gpuWatts: rate(.gpuEnergyNj) / 1e9,
            aneWatts: rate(.aneEnergyNj) / 1e9,
            physFootprint: b.physFootprint,
            tasksStarted: counterDelta(a.tasksStarted, b.tasksStarted)
        )
    }
}

public struct CoalitionSnapshot: Sendable {
    public var takenAt: UInt64
    public var usage: [UInt64: CoalitionUsage]
    public var members: [UInt64: [pid_t]]
}

/// Reads resource-coalition usage. Uses `coalition_info_resource_usage`, which is exported
/// by libsystem_kernel but not declared in the SDK, and `proc_pidinfo` flavor 20
/// (PROC_PIDCOALITIONINFO). Both are private; `isAvailable` is false if the symbol is gone.
public final class CoalitionCollector {
    private typealias ResourceUsageFn = @convention(c) (UInt64, UnsafeMutableRawPointer?, Int) -> Int32
    private static let procPidCoalitionInfo: Int32 = 20
    private let resourceUsage: ResourceUsageFn?

    public init() {
        resourceUsage = PrivateSymbol.load("coalition_info_resource_usage", as: ResourceUsageFn.self)
    }

    public var isAvailable: Bool { resourceUsage != nil }

    /// Resource coalition id for a pid (index 0 of `coalition_id[COALITION_NUM_TYPES]`).
    public func coalitionID(pid: pid_t) -> UInt64? {
        var buffer = [UInt64](repeating: 0, count: 5)
        let result = buffer.withUnsafeMutableBytes {
            proc_pidinfo(pid, Self.procPidCoalitionInfo, 1, $0.baseAddress, Int32($0.count))
        }
        guard result > 0, buffer[0] != 0 else { return nil }
        return buffer[0]
    }

    public func usage(coalition id: UInt64) -> CoalitionUsage? {
        guard let resourceUsage else { return nil }
        var raw = [UInt64](repeating: 0, count: CoalitionUsage.fieldCount)
        let result = raw.withUnsafeMutableBytes { resourceUsage(id, $0.baseAddress, $0.count) }
        return result == 0 ? CoalitionUsage(raw: raw) : nil
    }

    public func snapshot(pids: [pid_t] = ProcessList.allPIDs()) -> CoalitionSnapshot {
        var members: [UInt64: [pid_t]] = [:]
        for pid in pids {
            if let id = coalitionID(pid: pid) { members[id, default: []].append(pid) }
        }
        var usage: [UInt64: CoalitionUsage] = [:]
        for id in members.keys {
            if let reading = self.usage(coalition: id) { usage[id] = reading }
        }
        return CoalitionSnapshot(takenAt: MachTime.now(), usage: usage, members: members)
    }
}
