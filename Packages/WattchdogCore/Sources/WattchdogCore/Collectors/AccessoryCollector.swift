import Foundation
import IOKit.ps

/// A Bluetooth accessory's battery as macOS reports it (Magic Keyboard, Trackpad, AirPods and case).
public struct AccessoryBattery: Codable, Sendable, Equatable {
    public var name: String
    public var percent: Int
    public var isCharging: Bool
    public var isCharged: Bool

    public init(name: String, percent: Int, isCharging: Bool = false, isCharged: Bool = false) {
        self.name = name
        self.percent = percent
        self.isCharging = isCharging
        self.isCharged = isCharged
    }

    /// Reads one IOPowerSources description; nil for anything that is not a present accessory.
    public init?(description: [String: Any]) {
        guard description[kIOPSTypeKey] as? String == "Accessory Source",
              (description[kIOPSIsPresentKey] as? Bool) ?? true,
              let name = description[kIOPSNameKey] as? String,
              let current = description[kIOPSCurrentCapacityKey] as? Int
        else { return nil }
        let max = (description[kIOPSMaxCapacityKey] as? Int).flatMap { $0 > 0 ? $0 : nil } ?? 100
        self.init(name: name,
                  percent: Int((Double(current) / Double(max) * 100).rounded()),
                  isCharging: (description[kIOPSIsChargingKey] as? Bool) ?? false,
                  isCharged: (description[kIOPSIsChargedKey] as? Bool) ?? false)
    }

    /// "charged", "charging" or nil.
    public var state: String? {
        isCharged ? "charged" : isCharging ? "charging" : nil
    }
}

/// Accessory batteries from IOPowerSources. The public `IOPSCopyPowerSourcesInfo` only returns the
/// internal battery and UPSes; accessories need the private `IOPSCopyPowerSourcesByType` with
/// type 4 (`kIOPSSourceForAccessories`), the same list `pmset -g accps` prints. No root needed.
public enum AccessoryCollector {
    private typealias CopyByType = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?
    private static let accessoriesType: Int32 = 4

    private static let copyByType = PrivateSymbol.load("IOPSCopyPowerSourcesByType", as: CopyByType.self)

    public static var isAvailable: Bool { copyByType != nil }

    /// Present accessories sorted by name, or empty when the call is unavailable.
    public static func sample() -> [AccessoryBattery] {
        guard let copyByType, let blob = copyByType(accessoriesType)?.takeRetainedValue() else { return [] }
        let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] ?? []
        return sources
            .compactMap { IOPSGetPowerSourceDescription(blob, $0)?.takeUnretainedValue() as? [String: Any] }
            .compactMap(AccessoryBattery.init(description:))
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
