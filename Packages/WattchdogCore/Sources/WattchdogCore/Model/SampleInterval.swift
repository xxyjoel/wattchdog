/// How often the agent samples. Persisted in UserDefaults under `defaultsKey` as milliseconds.
public enum SampleInterval: Int, CaseIterable, Identifiable, Sendable {
    case ms250 = 250
    case ms500 = 500
    case s1 = 1_000
    case s10 = 10_000
    case s30 = 30_000

    public static let `default` = SampleInterval.s30
    public static let defaultsKey = "sampleIntervalMs"

    public var id: Int { rawValue }
    public var seconds: Double { Double(rawValue) / 1000 }
    public var duration: Duration { .milliseconds(rawValue) }
    public var label: String { rawValue < 1000 ? "\(rawValue)ms" : "\(rawValue / 1000)s" }

    /// Sparkline points: about a minute of history at fast rates, never fewer than 40
    /// (20 minutes at 30 s) and never more than 240.
    public var historyLength: Int { min(max(Int((60 / seconds).rounded()), 40), 240) }

    /// Below 30 s the header uses the SMC's live system power (refreshed ~1 Hz). The battery
    /// gauge's accumulators refresh about once a minute, so they only give a window average at 30 s.
    public var usesLiveSystemPower: Bool { rawValue < 30_000 }

    /// Fast rates opt out of App Nap, which would otherwise coalesce the timer while no window is open.
    public var needsTimerPrecision: Bool { rawValue < 10_000 }
}
