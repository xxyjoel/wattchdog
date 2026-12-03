import Darwin

/// Converts mach_absolute_time ticks to seconds. Apple Silicon ticks at 24 MHz, Intel at 1 GHz.
public enum MachTime {
    public static let nanosPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom)
    }()

    public static func seconds(ticks: UInt64) -> Double {
        Double(ticks) * nanosPerTick / 1e9
    }

    public static func now() -> UInt64 { mach_absolute_time() }
}

/// Resolves private symbols at runtime so a missing symbol degrades a collector instead of
/// preventing launch.
enum PrivateSymbol {
    static func load<T>(_ name: String, library: String? = nil, as type: T.Type) -> T? {
        var handle = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        if let library, let opened = dlopen(library, RTLD_LAZY) {
            handle = opened
        }
        guard let symbol = dlsym(handle, name) else { return nil }
        return unsafeBitCast(symbol, to: type)
    }
}

/// Counter delta that treats a decrease (counter reset, pid reuse) as zero.
@inline(__always)
func counterDelta(_ previous: UInt64, _ current: UInt64) -> UInt64 {
    current >= previous ? current - previous : 0
}
