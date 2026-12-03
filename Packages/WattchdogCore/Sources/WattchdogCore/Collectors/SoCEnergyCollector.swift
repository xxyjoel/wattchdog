import Foundation

public struct SoCPower: Sendable, Equatable {
    public var cpuWatts: Double
    public var gpuWatts: Double
    public var aneWatts: Double
    public var dramWatts: Double
    /// Every "Energy Model" channel in watts, keyed by channel name (for exploration).
    public var channels: [String: Double]

    /// The scope that coalition energy covers: CPU + GPU + ANE.
    public var computeWatts: Double { cpuWatts + gpuWatts + aneWatts }

    /// Top-level channels outside compute and DRAM: fabric (DCS, AMCC), display engine, ISP,
    /// media encoders. Per-cluster and per-core channels are already inside "CPU Energy".
    public var fabricWatts: Double {
        channels.filter { !Self.isComputeOrSubchannel($0.key) }.reduce(0) { $0 + $1.value }
    }

    /// Everything the SoC model reports.
    public var socWatts: Double { computeWatts + dramWatts + fabricWatts }

    static func isComputeOrSubchannel(_ name: String) -> Bool {
        name.contains("CPU") || name.contains("DTL") || name.hasPrefix("GPU")
            || name.hasPrefix("ANE") || name.hasPrefix("DRAM")
    }
}

/// Reads the "Energy Model" group from the private libIOReport. A subscription is created once
/// and each `sample()` returns power averaged since the previous call (nil on the first call).
public final class SoCEnergyCollector {
    private typealias CopyChannelsInGroup = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> UnsafeMutableRawPointer?
    private typealias CreateSubscription = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer, UnsafeMutablePointer<UnsafeMutableRawPointer?>, UInt64, UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?
    private typealias CreateSamples = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?
    private typealias CreateSamplesDelta = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?
    private typealias ChannelGetString = @convention(c) (UnsafeMutableRawPointer) -> UnsafeMutableRawPointer?
    private typealias SimpleGetIntegerValue = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int64

    private static let library = "/usr/lib/libIOReport.dylib"

    private let createSamples: CreateSamples
    private let createSamplesDelta: CreateSamplesDelta
    private let channelName: ChannelGetString
    private let unitLabel: ChannelGetString
    private let integerValue: SimpleGetIntegerValue
    private let subscription: UnsafeMutableRawPointer
    private let subscribedChannels: CFMutableDictionary
    private var previous: (sample: CFDictionary, at: UInt64)?

    public init?() {
        guard
            let copyChannels = PrivateSymbol.load("IOReportCopyChannelsInGroup", library: Self.library, as: CopyChannelsInGroup.self),
            let createSubscription = PrivateSymbol.load("IOReportCreateSubscription", library: Self.library, as: CreateSubscription.self),
            let createSamples = PrivateSymbol.load("IOReportCreateSamples", library: Self.library, as: CreateSamples.self),
            let createSamplesDelta = PrivateSymbol.load("IOReportCreateSamplesDelta", library: Self.library, as: CreateSamplesDelta.self),
            let channelName = PrivateSymbol.load("IOReportChannelGetChannelName", library: Self.library, as: ChannelGetString.self),
            let unitLabel = PrivateSymbol.load("IOReportChannelGetUnitLabel", library: Self.library, as: ChannelGetString.self),
            let integerValue = PrivateSymbol.load("IOReportSimpleGetIntegerValue", library: Self.library, as: SimpleGetIntegerValue.self),
            let channelsPointer = copyChannels("Energy Model" as CFString, nil, 0, 0, 0)
        else { return nil }

        let channels = Unmanaged<CFDictionary>.fromOpaque(channelsPointer).takeRetainedValue()
        guard let desired = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, CFDictionaryGetCount(channels), channels) else { return nil }

        var subscribedPointer: UnsafeMutableRawPointer?
        guard
            let subscription = createSubscription(nil, Unmanaged.passUnretained(desired).toOpaque(), &subscribedPointer, 0, nil),
            let subscribedPointer
        else { return nil }

        self.createSamples = createSamples
        self.createSamplesDelta = createSamplesDelta
        self.channelName = channelName
        self.unitLabel = unitLabel
        self.integerValue = integerValue
        self.subscription = subscription
        self.subscribedChannels = Unmanaged<CFMutableDictionary>.fromOpaque(subscribedPointer).takeRetainedValue()
    }

    public func sample() -> SoCPower? {
        let now = MachTime.now()
        guard let pointer = createSamples(subscription, Unmanaged.passUnretained(subscribedChannels).toOpaque(), nil) else { return nil }
        let current = Unmanaged<CFDictionary>.fromOpaque(pointer).takeRetainedValue()
        defer { previous = (current, now) }
        guard let previous else { return nil }

        guard let deltaPointer = createSamplesDelta(
            Unmanaged.passUnretained(previous.sample).toOpaque(),
            Unmanaged.passUnretained(current).toOpaque(),
            nil
        ) else { return nil }
        let delta = Unmanaged<CFDictionary>.fromOpaque(deltaPointer).takeRetainedValue() as NSDictionary
        let seconds = MachTime.seconds(ticks: counterDelta(previous.at, now))
        guard seconds > 0, let items = delta["IOReportChannels"] as? [NSDictionary] else { return nil }

        var channels: [String: Double] = [:]
        for item in items {
            let opaque = Unmanaged.passUnretained(item).toOpaque()
            guard let namePointer = channelName(opaque) else { continue }
            let name = Unmanaged<CFString>.fromOpaque(namePointer).takeUnretainedValue() as String
            let unit = unitLabel(opaque).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? ""
            guard let scale = Self.joulesPerUnit(unit) else { continue }
            channels[name, default: 0] += Double(integerValue(opaque, 0)) * scale / seconds
        }

        func sum(_ predicate: (String) -> Bool) -> Double {
            channels.filter { predicate($0.key) }.reduce(0) { $0 + $1.value }
        }
        return SoCPower(
            cpuWatts: channels["CPU Energy"] ?? 0,
            gpuWatts: channels["GPU Energy"] ?? 0,
            aneWatts: sum { $0.hasPrefix("ANE") },
            dramWatts: sum { $0.hasPrefix("DRAM") },
            channels: channels
        )
    }

    static func joulesPerUnit(_ unit: String) -> Double? {
        switch unit.trimmingCharacters(in: .whitespaces) {
        case "J": 1
        case "mJ": 1e-3
        case "uJ", "µJ": 1e-6
        case "nJ": 1e-9
        default: nil
        }
    }
}
