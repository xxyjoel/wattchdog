import Foundation
import IOKit

/// Accumulated GPU time per pid, from the `AppUsage` property of each AGX user client attached
/// to the IOAccelerator service. No root needed.
public enum GPUClientCollector {
    public static func accumulatedGPUTimeByPID() -> [pid_t: UInt64] {
        let accelerator = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
        guard accelerator != IO_OBJECT_NULL else { return [:] }
        defer { IOObjectRelease(accelerator) }

        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }

        var totals: [pid_t: UInt64] = [:]
        while case let child = IOIteratorNext(iterator), child != IO_OBJECT_NULL {
            defer { IOObjectRelease(child) }
            guard
                let creator = property(child, "IOUserClientCreator") as? String,
                let pid = parsePID(fromCreator: creator),
                let usage = property(child, "AppUsage") as? [[String: Any]]
            else { continue }
            let time = usage.reduce(UInt64(0)) { $0 + ((($1["accumulatedGPUTime"]) as? NSNumber)?.uint64Value ?? 0) }
            totals[pid, default: 0] += time
        }
        return totals
    }

    /// Parses "pid 405, WindowServer".
    static func parsePID(fromCreator creator: String) -> pid_t? {
        guard creator.hasPrefix("pid ") else { return nil }
        let digits = creator.dropFirst(4).prefix { $0.isNumber }
        return pid_t(digits)
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}
