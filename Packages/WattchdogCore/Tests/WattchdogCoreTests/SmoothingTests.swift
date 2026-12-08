import Foundation
import Testing
@testable import WattchdogCore

@Test func smoothingIsWeightedByTimeNotSamples() {
    var oneStep = SmoothedValues(timeConstant: 60)
    oneStep.update(["a": 0], seconds: 1)
    oneStep.update(["a": 10], seconds: 30)

    var manySteps = SmoothedValues(timeConstant: 60)
    manySteps.update(["a": 0], seconds: 1)
    for _ in 0..<120 { manySteps.update(["a": 10], seconds: 0.25) }

    let expected = 10 * (1 - exp(-0.5))
    #expect(abs(oneStep.values["a"]! - expected) < 1e-9)
    #expect(abs(manySteps.values["a"]! - expected) < 1e-9)
}

@Test func smoothingSeedsThenStartsNewKeysFromZero() {
    var smoothed = SmoothedValues(timeConstant: 60)
    smoothed.update(["a": 4], seconds: 30)
    #expect(smoothed.values["a"] == 4)
    smoothed.update(["a": 4, "b": 4], seconds: 30)
    #expect(smoothed.values["a"] == 4)
    #expect(abs(smoothed.values["b"]! - 4 * (1 - exp(-0.5))) < 1e-9)
}

@Test func smoothingDecaysAndPrunesMissingKeys() {
    var smoothed = SmoothedValues(timeConstant: 60, pruneBelow: 0.01)
    smoothed.update(["gone": 1, "idle": 0], seconds: 1)
    smoothed.update(["idle": 0], seconds: 60)
    #expect(abs(smoothed.values["gone"]! - exp(-1)) < 1e-9)
    smoothed.update(["idle": 0], seconds: 600)
    #expect(smoothed.values["gone"] == nil)
    #expect(smoothed.values["idle"] == 0) // still present in the sample, so kept
}

@Test func stickyTopFillsThenRanks() {
    var top = StickyTop(count: 2)
    #expect(top.select(from: ["a": 1, "b": 3, "c": 2]) == ["b", "c"])
}

@Test func stickyTopNeedsAMarginToDisplaceAMember() {
    var top = StickyTop(count: 2, relativeMargin: 0.15, absoluteMargin: 0.05)
    _ = top.select(from: ["a": 3, "b": 1.0, "c": 0.9])
    // c edges past b, but not by 15%: b keeps its place.
    #expect(top.select(from: ["a": 3, "b": 1.0, "c": 1.1]) == ["a", "b"])
    // c clears the margin.
    #expect(top.select(from: ["a": 3, "b": 1.0, "c": 1.2]) == ["a", "c"])
    // The absolute margin matters for small values: 0.04 W ahead is not enough.
    var small = StickyTop(count: 1, relativeMargin: 0.15, absoluteMargin: 0.05)
    _ = small.select(from: ["x": 0.10, "y": 0.05])
    #expect(small.select(from: ["x": 0.10, "y": 0.14]) == ["x"])
    #expect(small.select(from: ["x": 0.10, "y": 0.16]) == ["y"])
}

@Test func stickyTopReplacesMembersThatDisappear() {
    var top = StickyTop(count: 2)
    _ = top.select(from: ["a": 3, "b": 2, "c": 1])
    #expect(top.select(from: ["a": 3, "c": 1]) == ["a", "c"])
}

@Test func stickyTopLetsSeveralStrongNewcomersIn() {
    var top = StickyTop(count: 3)
    _ = top.select(from: ["a": 1, "b": 0.9, "c": 0.8])
    #expect(top.select(from: ["a": 1, "b": 0.9, "c": 0.8, "x": 5, "y": 4]) == ["x", "y", "a"])
}

@Test func cpuLoadUsesWrappingDeltas() {
    let before = CPUTicks(user: UInt32.max - 9, system: 100, idle: 1_000, nice: 0)
    let after = CPUTicks(user: 20, system: 130, idle: 1_040, nice: 0) // user wrapped: +30
    let load = CPULoad.between(before, after)!
    #expect(abs(load.user - 0.3) < 1e-9)
    #expect(abs(load.system - 0.3) < 1e-9)
    #expect(CPULoad.between(after, after) == nil)
}

@Test func liveLoadReadingsAreInRange() throws {
    let ticks = try #require(LoadCollector.cpuTicks())
    #expect(ticks.idle > 0)
    let memory = try #require(LoadCollector.memoryPressure())
    #expect((0...100).contains(memory.percent))
    #expect([1, 2, 4].contains(memory.level))
}
