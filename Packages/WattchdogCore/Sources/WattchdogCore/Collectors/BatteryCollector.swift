import Foundation
import IOKit

public struct BatterySample: Sendable, Equatable {
    public var percent: Int
    public var externalConnected: Bool
    public var isCharging: Bool
    /// Negative while discharging.
    public var instantAmperageMA: Int
    public var voltageMV: Int
    /// The gauge's modelled cell temperature (`VirtualTemperature`), else its own sensor (`Temperature`).
    /// The modelled value tracks the SMC cell sensors (TB0T–TB2T) within a degree; the gauge sensor reads ~3 °C low.
    public var temperatureC: Double
    /// `PowerTelemetryData.SystemLoad`; milliwatts (inferred, matches amps × volts on battery).
    public var systemLoadMW: Int?
    /// Minutes to empty while discharging. The gauge reports 65535 (nil here) while it settles.
    public var timeRemainingMinutes: Int?
    /// Minutes to full while charging.
    public var timeToFullMinutes: Int? = nil
    public var cycleCount: Int
    /// Health: full-charge capacity as a share of design capacity (`AppleRawMaxCapacity / DesignCapacity`).
    public var maxCapacityPercent: Double?
    /// Running sum of SystemLoad samples and how many were summed. The instant fields refresh
    /// slowly, so window averages come from these accumulators instead.
    public var accumulatedSystemLoad: UInt64 = 0
    public var systemLoadAccumulatorCount: UInt64 = 0

    /// Average system draw between two readings, or nil if the gauge has not ticked.
    public static func averageSystemWatts(from a: BatterySample, to b: BatterySample) -> Double? {
        let count = counterDelta(a.systemLoadAccumulatorCount, b.systemLoadAccumulatorCount)
        guard count > 0 else { return nil }
        return Double(counterDelta(a.accumulatedSystemLoad, b.accumulatedSystemLoad)) / Double(count) / 1000
    }

    public var batteryWatts: Double {
        Double(abs(instantAmperageMA)) * Double(voltageMV) / 1e6
    }

    /// Power into the battery: negative while discharging, positive while charging.
    public var signedBatteryWatts: Double {
        Double(instantAmperageMA) * Double(voltageMV) / 1e6
    }

    /// Energy into (positive) or out of (negative) the battery between two readings: battery power
    /// integrated over the interval (trapezoid). The gauge refreshes about once a minute, so single
    /// intervals are lumpy but a running total converges. Integrating power rather than differencing
    /// `AppleRawCurrentCapacity` keeps the gauge's capacity steps on plug and unplug out of the total.
    public static func energyWattHours(from a: BatterySample, to b: BatterySample, seconds: Double) -> Double {
        guard seconds > 0 else { return 0 }
        return (a.signedBatteryWatts + b.signedBatteryWatts) / 2 * seconds / 3600
    }

    /// Best available whole-system draw: telemetry when present, else battery amps × volts.
    public var systemWatts: Double {
        if let systemLoadMW, systemLoadMW > 0 { return Double(systemLoadMW) / 1000 }
        return batteryWatts
    }
}

public enum BatteryCollector {
    public static func sample() -> BatterySample? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }

        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let properties = unmanaged?.takeRetainedValue() as? [String: Any]
        else { return nil }

        func int(_ key: String) -> Int? { (properties[key] as? NSNumber)?.intValue }
        func bool(_ key: String) -> Bool { (properties[key] as? NSNumber)?.boolValue ?? false }

        let telemetry = properties["PowerTelemetryData"] as? [String: Any]
        let design = int("DesignCapacity") ?? 0
        let rawMax = int("AppleRawMaxCapacity") ?? 0
        func minutes(_ key: String) -> Int? { int(key).flatMap { $0 == 65535 ? nil : $0 } }

        return BatterySample(
            percent: int("CurrentCapacity") ?? 0,
            externalConnected: bool("ExternalConnected"),
            isCharging: bool("IsCharging"),
            instantAmperageMA: int("InstantAmperage") ?? int("Amperage") ?? 0,
            voltageMV: int("Voltage") ?? 0,
            temperatureC: Double(int("VirtualTemperature") ?? int("Temperature") ?? 0) / 100,
            systemLoadMW: (telemetry?["SystemLoad"] as? NSNumber)?.intValue,
            timeRemainingMinutes: minutes("TimeRemaining"),
            timeToFullMinutes: minutes("AvgTimeToFull"),
            cycleCount: int("CycleCount") ?? 0,
            maxCapacityPercent: design > 0 ? Double(rawMax) / Double(design) * 100 : nil,
            accumulatedSystemLoad: (telemetry?["AccumulatedSystemLoad"] as? NSNumber)?.uint64Value ?? 0,
            systemLoadAccumulatorCount: (telemetry?["SystemLoadAccumulatorCount"] as? NSNumber)?.uint64Value ?? 0
        )
    }
}
