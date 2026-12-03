import Testing
@testable import WattchdogCore

@Test func counterDeltaTreatsDecreaseAsZero() {
    #expect(counterDelta(4, 10) == 6)
    #expect(counterDelta(10, 4) == 0)
}

@Test func coalitionRatesConvertUnits() {
    let before = [UInt64](repeating: 0, count: CoalitionUsage.fieldCount)
    var after = before
    after[CoalitionUsage.Field.energy.rawValue] = 2_000_000_000            // 2 J
    after[CoalitionUsage.Field.gpuEnergyNj.rawValue] = 1_000_000_000       // 1 J
    after[CoalitionUsage.Field.gpuTime.rawValue] = 500_000_000             // 0.5 s
    after[CoalitionUsage.Field.platformIdleWakeups.rawValue] = 100
    after[CoalitionUsage.Field.cpuTime.rawValue] = UInt64((1e9 / MachTime.nanosPerTick).rounded()) // 1 s
    after[CoalitionUsage.Field.physFootprint.rawValue] = 42

    let rates = CoalitionRates.between(CoalitionUsage(raw: before), CoalitionUsage(raw: after), seconds: 2)

    #expect(abs(rates.watts - 1) < 1e-9)
    #expect(abs(rates.gpuWatts - 0.5) < 1e-9)
    #expect(abs(rates.gpuBusyFraction - 0.25) < 1e-9)
    #expect(rates.idleWakeupsPerSecond == 50)
    #expect(abs(rates.cpuCores - 0.5) < 1e-6)
    #expect(rates.physFootprint == 42)
}

@Test func coalitionFieldLayoutMatchesXNU() {
    #expect(CoalitionUsage.Field.energy.rawValue == 11)
    #expect(CoalitionUsage.Field.energyBilledToMe.rawValue == 20)
    #expect(CoalitionUsage.Field.cpuInstructions.rawValue == 31)
    #expect(CoalitionUsage.Field.physFootprint.rawValue == 40)
    #expect(CoalitionUsage.Field.swapins.rawValue == CoalitionUsage.fieldCount - 1)
}

@Test func processRatesRejectPIDReuse() {
    let a = ProcessUsage(pid: 7, startAbsTime: 100, cpuTicks: 0, idleWakeups: 0, interruptWakeups: 0,
                         physFootprint: 0, diskBytesRead: 0, diskBytesWritten: 0, energyNj: 0, billedEnergy: 0)
    var b = a
    b.energyNj = 3_000_000_000
    #expect(abs((ProcessRates.between(a, b, seconds: 3)?.watts ?? 0) - 1) < 1e-9)

    b.startAbsTime = 200
    #expect(ProcessRates.between(a, b, seconds: 3) == nil)
}

@Test func displayNamePrefersOutermostBundle() {
    let chrome = [
        "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper",
        "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    ]
    #expect(ProcessList.displayName(forPaths: chrome) == "Google Chrome")
    #expect(ProcessList.displayName(forPaths: ["/usr/libexec/trustd"]) == "trustd")
    #expect(ProcessList.displayName(forPaths: []) == nil)
}

@Test func ioReportUnitScaling() {
    #expect(SoCEnergyCollector.joulesPerUnit("mJ") == 1e-3)
    #expect(SoCEnergyCollector.joulesPerUnit("uJ") == 1e-6)
    #expect(SoCEnergyCollector.joulesPerUnit("nJ") == 1e-9)
    #expect(SoCEnergyCollector.joulesPerUnit("ms") == nil)
}

@Test func socFabricExcludesComputeAndSubchannels() {
    let power = SoCPower(cpuWatts: 1.3, gpuWatts: 0.1, aneWatts: 0, dramWatts: 0.3, channels: [
        "CPU Energy": 1.3, "PACC1_CPU": 0.9, "EACC_CPU0": 0.1, "PCPU1DTL012": 0.1,
        "GPU Energy": 0.1, "GPU": 0.1, "DRAM": 0.3, "DCS": 0.75, "AMCC": 0.6, "DISP": 0.1,
    ])
    #expect(abs(power.fabricWatts - 1.45) < 1e-9)
    #expect(abs(power.socWatts - 3.15) < 1e-9)
}

@Test func gpuCreatorParsing() {
    #expect(GPUClientCollector.parsePID(fromCreator: "pid 405, WindowServer") == 405)
    #expect(GPUClientCollector.parsePID(fromCreator: "launchd") == nil)
}

@Test func batteryEnergyIntegratesPower() {
    let before = BatterySample(percent: 54, externalConnected: false, isCharging: false, instantAmperageMA: -1667,
                               voltageMV: 11500, temperatureC: 33, systemLoadMW: nil, timeRemainingMinutes: 114,
                               cycleCount: 220, maxCapacityPercent: 84)
    var after = before
    after.instantAmperageMA = -1000 // -11.5 W

    #expect(abs(before.signedBatteryWatts - -19.17) < 0.01)
    #expect(before.batteryWatts > 0)
    // (-19.1705 W + -11.5 W) / 2 over 3600 s
    #expect(abs(BatterySample.energyWattHours(from: before, to: after, seconds: 3600) - -15.33525) < 1e-9)
    #expect(BatterySample.energyWattHours(from: before, to: after, seconds: 0) == 0)

    after.instantAmperageMA = 2000 // charging at 23 W
    after.isCharging = true
    #expect(BatterySample.energyWattHours(from: after, to: after, seconds: 1800) == 11.5)
}

@Test func sampleIntervals() {
    #expect(SampleInterval.allCases.map(\.label) == ["250ms", "500ms", "1s", "10s", "30s"])
    #expect(SampleInterval.allCases.map(\.historyLength) == [240, 120, 60, 40, 40])
    #expect(SampleInterval.default == .s30)
    #expect(!SampleInterval.s30.usesLiveSystemPower && SampleInterval.s10.usesLiveSystemPower)
    #expect(SampleInterval.ms500.needsTimerPrecision && !SampleInterval.s10.needsTimerPrecision)
    #expect(SMCReader.fourCC("PSTR") == 0x5053_5452)
}
