import Foundation

/// Exponentially weighted moving averages keyed by name. Each update is weighted by the time
/// it covers, so the smoothing is the same at every sample interval.
public struct SmoothedValues: Sendable, Equatable {
    /// Seconds for a step change to reach about 63% of its new value.
    public let timeConstant: Double
    /// Keys missing from a sample decay toward zero and are dropped once below this.
    public let pruneBelow: Double
    public private(set) var values: [String: Double] = [:]
    private var seeded = false

    public init(timeConstant: Double, pruneBelow: Double = 0.001) {
        precondition(timeConstant > 0)
        self.timeConstant = timeConstant
        self.pruneBelow = pruneBelow
    }

    /// Folds in one sample covering `seconds`. The first sample seeds the averages. After that a
    /// new key starts from zero, and a key missing from the sample counts as zero.
    public mutating func update(_ sample: [String: Double], seconds: Double) {
        guard seeded else {
            values = sample
            seeded = true
            return
        }
        let alpha = seconds > 0 ? 1 - exp(-seconds / timeConstant) : 0
        for key in Set(values.keys).union(sample.keys) {
            let previous = values[key] ?? 0
            values[key] = previous + alpha * ((sample[key] ?? 0) - previous)
        }
        values = values.filter { sample[$0.key] != nil || $0.value >= pruneBelow }
    }
}

/// Keeps a top-N list steady: a newcomer takes a place only when it beats the weakest member by a
/// margin, so two near-equal apps at the cutoff don't trade places every sample.
public struct StickyTop: Sendable, Equatable {
    public let count: Int
    /// A challenger needs more than `weakest + max(weakest × relativeMargin, absoluteMargin)`.
    public let relativeMargin: Double
    public let absoluteMargin: Double
    public private(set) var members: [String] = []

    public init(count: Int, relativeMargin: Double = 0.15, absoluteMargin: Double = 0.05) {
        self.count = count
        self.relativeMargin = relativeMargin
        self.absoluteMargin = absoluteMargin
    }

    /// Picks up to `count` keys from `values` and returns them highest first.
    public mutating func select(from values: [String: Double]) -> [String] {
        func ranked(_ keys: some Sequence<String>) -> [String] {
            keys.sorted { (values[$0] ?? 0, $1) > (values[$1] ?? 0, $0) }
        }
        var kept = ranked(members.filter { values[$0] != nil }).prefix(count).map { $0 }
        var challengers = ranked(values.keys.filter { !kept.contains($0) })[...]
        while kept.count < count, let next = challengers.popFirst() { kept.append(next) }
        kept = ranked(kept)
        while let challenger = challengers.first, let weakest = kept.last {
            let bar = (values[weakest] ?? 0)
            guard (values[challenger] ?? 0) > bar + max(bar * relativeMargin, absoluteMargin) else { break }
            kept[kept.count - 1] = challenger
            challengers.removeFirst()
            kept = ranked(kept)
        }
        members = ranked(kept)
        return members
    }
}
