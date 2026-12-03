import Foundation
import WattchdogCore

// wattchdog probe [--seconds N] [--top K] [--channels]
// Samples every data source twice, prints rates, and checks the Phase 1 spike questions.

let arguments = Array(CommandLine.arguments.dropFirst())

func option(_ name: String, default value: Double) -> Double {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count,
          let parsed = Double(arguments[index + 1]) else { return value }
    return parsed
}

func pad(_ text: String, _ width: Int) -> String {
    text.count >= width ? String(text.prefix(width)) : text + String(repeating: " ", count: width - text.count)
}

func megabytes(_ bytes: UInt64) -> String { String(format: "%.0f MB", Double(bytes) / 1_048_576) }

func verdict(_ pass: Bool?) -> String {
    switch pass {
    case .some(true): "PASS"
    case .some(false): "FAIL"
    case .none: "N/A "
    }
}

func runProbe() {
    let seconds = option("--seconds", default: 5)
    let top = Int(option("--top", default: 12))
    let showChannels = arguments.contains("--channels")

    let coalitions = CoalitionCollector()
    let soc = SoCEnergyCollector()

    let batteryA = BatteryCollector.sample()
    _ = soc?.sample()
    let pidsA = ProcessList.allPIDs()
    let coalitionA = coalitions.snapshot(pids: pidsA)
    let rusageA = Dictionary(pidsA.compactMap(RusageCollector.sample).map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
    let gpuA = GPUClientCollector.accumulatedGPUTimeByPID()
    let gpuAt = MachTime.now()

    Thread.sleep(forTimeInterval: seconds)

    let socPower = soc?.sample()
    let pidsB = ProcessList.allPIDs()
    let coalitionB = coalitions.snapshot(pids: pidsB)
    let rusageB = Dictionary(pidsB.compactMap(RusageCollector.sample).map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
    let gpuB = GPUClientCollector.accumulatedGPUTimeByPID()
    let gpuSeconds = MachTime.seconds(ticks: MachTime.now() - gpuAt)
    let battery = BatteryCollector.sample()
    let system = SystemCollector.sample()

    print(String(format: "Wattchdog probe: %.1f s sample, %d processes\n", seconds, pidsB.count))

    if let battery {
        let state = battery.externalConnected ? (battery.isCharging ? "charging" : "on AC") : "discharging"
        print(String(format: "Battery   %.1f W system (%+.2f W into the battery) · %@ · %d%% · %.1f °C · %d cycles · health %.0f%%",
                     battery.systemWatts, battery.signedBatteryWatts, state, battery.percent, battery.temperatureC,
                     battery.cycleCount, battery.maxCapacityPercent ?? 0))
        let minutes = battery.isCharging ? battery.timeToFullMinutes : battery.timeRemainingMinutes
        print("          time \(minutes.map { "\($0 / 60)h \($0 % 60)m \(battery.isCharging ? "to full" : "remaining")" } ?? "n/a")"
              + (batteryA.map { String(format: " · %+.3f Wh over the window",
                                           BatterySample.energyWattHours(from: $0, to: battery, seconds: seconds)) } ?? ""))
    } else {
        print("Battery   unavailable")
    }

    print(SMCReader().flatMap { $0.systemWatts() }.map { String(format: "SMC       PSTR %.2f W whole-system (live, ~1 Hz)", $0) }
          ?? "SMC       PSTR unavailable")

    let accessories = AccessoryCollector.sample()
    print(AccessoryCollector.isAvailable ? "Accessories  \(accessories.count)" : "Accessories  IOPSCopyPowerSourcesByType unavailable")
    for accessory in accessories {
        print("          \(accessory.percent)%\(accessory.state.map { " \($0)" } ?? "")  \(accessory.name)")
    }

    if let socPower {
        print(String(format: "SoC       CPU %.2f W · GPU %.2f W · ANE %.2f W · DRAM %.2f W · fabric/display engine %.2f W  → SoC %.2f W",
                     socPower.cpuWatts, socPower.gpuWatts, socPower.aneWatts, socPower.dramWatts,
                     socPower.fabricWatts, socPower.socWatts))
        if let batteryA, let battery, let average = BatterySample.averageSystemWatts(from: batteryA, to: battery) {
            print(String(format: "Outside   %.2f W not measured by the SoC model (display backlight, SSD, Wi-Fi, USB, conversion loss); window average system %.2f W",
                         max(average - socPower.socWatts, 0), average))
        } else {
            print("Outside   n/a: the battery gauge did not tick during the window (use --seconds 30 or more)")
        }
        if showChannels {
            for (name, watts) in socPower.channels.sorted(by: { $0.value > $1.value }) where watts > 0.001 {
                print(String(format: "          %-28@ %.3f W", name as NSString, watts))
            }
        }
    } else {
        print("SoC       IOReport unavailable")
    }

    // Coalitions
    let coalitionSeconds = MachTime.seconds(ticks: coalitionB.takenAt - coalitionA.takenAt)
    struct Row { var name: String; var pids: Int; var rates: CoalitionRates }
    var rows: [Row] = []
    for (id, after) in coalitionB.usage {
        guard let before = coalitionA.usage[id] else { continue }
        let members = coalitionB.members[id] ?? []
        let name = ProcessList.displayName(forPaths: members.sorted().compactMap(ProcessList.path))
            ?? members.first.flatMap(ProcessList.name) ?? "coalition \(id)"
        rows.append(Row(name: name, pids: members.count, rates: .between(before, after, seconds: coalitionSeconds)))
    }
    let cpuWatts = rows.reduce(0) { $0 + $1.rates.watts }
    let gpuWatts = rows.reduce(0) { $0 + $1.rates.gpuWatts }
    let aneWatts = rows.reduce(0) { $0 + $1.rates.aneWatts }
    let coalitionCompute = cpuWatts + gpuWatts + aneWatts

    print(String(format: "\nCoalitions  %d groups read of %d · energy CPU %.2f W + GPU %.2f W + ANE %.2f W = %.2f W",
                 coalitionB.usage.count, coalitionB.members.count, cpuWatts, gpuWatts, aneWatts, coalitionCompute))
    print("  " + pad("watts", 8) + pad("cpu", 7) + pad("wake/s", 8) + pad("gpu%", 6) + pad("disk w/s", 10) + pad("memory", 9) + "name (pids)")
    for row in rows.sorted(by: { $0.rates.watts + $0.rates.gpuWatts > $1.rates.watts + $1.rates.gpuWatts }).prefix(top) {
        let r = row.rates
        print("  " + pad(String(format: "%.3f", r.watts + r.gpuWatts + r.aneWatts), 8)
              + pad(String(format: "%.0f%%", r.cpuCores * 100), 7)
              + pad(String(format: "%.0f", r.idleWakeupsPerSecond + r.interruptWakeupsPerSecond), 8)
              + pad(String(format: "%.0f", r.gpuBusyFraction * 100), 6)
              + pad(megabytes(UInt64(r.diskWriteBytesPerSecond)), 10)
              + pad(megabytes(r.physFootprint), 9)
              + "\(row.name) (\(row.pids))")
    }

    // Per-process rusage (own user)
    var ownRates: [(pid_t, ProcessRates)] = []
    for (pid, after) in rusageB {
        if let before = rusageA[pid], let rates = ProcessRates.between(before, after, seconds: coalitionSeconds) {
            ownRates.append((pid, rates))
        }
    }
    let energyPopulated = rusageB.values.filter { $0.energyNj > 0 }.count
    print(String(format: "\nOwn processes  %d readable via rusage · ri_energy_nj populated for %d · sum %.2f W",
                 rusageB.count, energyPopulated, ownRates.reduce(0) { $0 + $1.1.watts }))
    for (pid, rates) in ownRates.sorted(by: { $0.1.watts > $1.1.watts }).prefix(6) {
        print(String(format: "  %.3f W  %3.0f%%  %@  %@ (%d)", rates.watts, rates.cpuCores * 100,
                     megabytes(rates.physFootprint) as NSString, (ProcessList.name(pid: pid) ?? "?") as NSString, pid))
    }

    // GPU clients
    var gpuBusy: [(pid_t, Double)] = []
    for (pid, after) in gpuB {
        let delta = after >= (gpuA[pid] ?? after) ? after - (gpuA[pid] ?? after) : 0
        if delta > 0 { gpuBusy.append((pid, Double(delta) / 1e9 / gpuSeconds)) }
    }
    let agxBusy = gpuBusy.reduce(0) { $0 + $1.1 }
    let coalitionGPUBusy = rows.reduce(0) { $0 + $1.rates.gpuBusyFraction }
    print(String(format: "\nGPU clients  %d pids with AGX user clients · busy %.1f%% (AGX) vs %.1f%% (coalitions)",
                 gpuB.count, agxBusy * 100, coalitionGPUBusy * 100))
    for (pid, busy) in gpuBusy.sorted(by: { $0.1 > $1.1 }).prefix(5) {
        print(String(format: "  %5.1f%%  %@ (%d)", busy * 100, (ProcessList.name(pid: pid) ?? "?") as NSString, pid))
    }

    print(String(format: "\nSystem  memory pressure %@ · swap %@ of %@ · thermal %@ · load %.1f on %d CPUs · uptime %.1f days",
                 system.memoryPressureName as NSString, megabytes(system.swapUsedBytes) as NSString,
                 megabytes(system.swapTotalBytes) as NSString, system.thermalStateName as NSString,
                 system.loadAverage1m, system.logicalCPUs, system.uptimeSeconds / 86_400))

    // Spike verdicts
    let windowServer = pidsB.first { ProcessList.path(pid: $0)?.hasSuffix("/WindowServer") == true }
    let rootReadable = windowServer.flatMap(coalitions.coalitionID).flatMap(coalitions.usage) != nil
    let energyRatio = socPower.map { $0.computeWatts > 0 ? coalitionCompute / $0.computeWatts : 0 }
    // Only the units are in question: a ns-vs-mach-tick mismatch would show up as a ~41× ratio.
    let gpuRatio = coalitionGPUBusy > 0.005 && agxBusy > 0 ? agxBusy / coalitionGPUBusy : nil

    print("\nSpike checks")
    print("  \(verdict(coalitions.isAvailable))  coalition_info_resource_usage resolved")
    print("  \(verdict(rootReadable))  coalition usage readable for a root-owned process (WindowServer)")
    print("  \(verdict(soc != nil && socPower != nil))  IOReport Energy Model readable without root")
    print("  \(verdict(energyRatio.map { (0.75...1.25).contains($0) }))  coalition energy within ±25% of SoC compute"
          + (energyRatio.map { String(format: " (ratio %.2f)", $0) } ?? ""))
    print("  \(verdict(rusageB.isEmpty ? nil : energyPopulated > 0))  ri_energy_nj populated for own processes")
    print("  \(verdict(gpuRatio.map { (0.25...4.0).contains($0) }))  AGX GPU time and coalition gpu_time share units (ns)"
          + (gpuRatio.map { String(format: " (ratio %.2f)", $0) } ?? " (GPU too idle to compare)"))
}

switch arguments.first {
case "probe", nil:
    runProbe()
default:
    print("usage: wattchdog probe [--seconds N] [--top K] [--channels]")
    exit(64)
}
