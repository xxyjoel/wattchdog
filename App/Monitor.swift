import Foundation
import Observation
import OSLog
import UserNotifications
import WattchdogCore
import WidgetKit

/// Samples on one coalesced loop and hands a snapshot to the popover and the widget.
@MainActor
@Observable
final class Monitor {
    private(set) var snapshot: WidgetSnapshot?
    private(set) var status = "Starting…"
    private(set) var interval: SampleInterval
    private(set) var load: SystemLoadHistory

    private let appsInSnapshot = 10
    /// App and service watts are ranked and shown as ~1-minute time-weighted averages, so the
    /// list doesn't reshuffle on every sample; sparklines keep the raw values.
    private let smoothingSeconds: Double = 60
    private let servicesPerApp = 4
    /// The widget reloads at most once a minute, so the file needs no more than this.
    private let snapshotWriteInterval: TimeInterval = 10
    /// Accessory levels change slowly and each read is an IPC to powerd.
    private let accessoryInterval: TimeInterval = 30

    private let coalitions = CoalitionCollector()
    private let soc = SoCEnergyCollector()
    private let smc = SMCReader()
    private let log = Logger(subsystem: "io.bluearch.wattchdog", category: "monitor")
    private var previousCoalitions: CoalitionSnapshot?
    private var previousBattery: BatterySample?
    private var previousRusage: [pid_t: ProcessUsage] = [:]
    private var serviceNames: [String: String] = [:] // ProcessUsage.identity → service name
    private var coalitionNames: [UInt64: (members: [pid_t], name: String)] = [:]
    private var accessories: [AccessoryBattery] = []
    private var lastAccessoryRead = Date.distantPast
    private var lastSnapshotWrite = Date.distantPast
    private var runTask: Task<Void, Never>?
    private var napActivity: NSObjectProtocol?

    private var systemHistory: RingBuffer
    private var appWatts: SmoothedValues
    private var serviceWatts: SmoothedValues
    private var topApps: StickyTop
    private var previousCPU: CPUTicks?
    private var appHistory: [String: RingBuffer] = [:]
    private var appLastSeen: [String: Int] = [:]
    private var sessionBatteryWattHours = 0.0
    private var tick = 0
    private var lastWidgetReload = Date.distantPast

    var menuBarTitle: String {
        snapshot?.systemWatts.map { String(format: "%4.1fW", $0) } ?? "--.-W"
    }

    init() {
        let interval = SampleInterval(rawValue: UserDefaults.standard.integer(forKey: SampleInterval.defaultsKey)) ?? .default
        self.interval = interval
        systemHistory = RingBuffer(capacity: interval.historyLength)
        load = SystemLoadHistory(capacity: interval.historyLength)
        appWatts = SmoothedValues(timeConstant: smoothingSeconds)
        serviceWatts = SmoothedValues(timeConstant: smoothingSeconds)
        topApps = StickyTop(count: appsInSnapshot)
        Task { await requestNotifications() }
        start()
    }

    /// Applies a new interval immediately: restarts the loop and clears the sparklines and graphs,
    /// which would otherwise mix sampling rates. The averages are weighted by time, so they carry over.
    func setInterval(_ newInterval: SampleInterval) {
        guard newInterval != interval else { return }
        interval = newInterval
        UserDefaults.standard.set(newInterval.rawValue, forKey: SampleInterval.defaultsKey)
        systemHistory = RingBuffer(capacity: newInterval.historyLength)
        load = SystemLoadHistory(capacity: newInterval.historyLength)
        appHistory = [:]
        appLastSeen = [:]
        start()
    }

    private func start() {
        runTask?.cancel()
        if interval.needsTimerPrecision, napActivity == nil {
            napActivity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                                reason: "Sampling power every \(interval.label)")
        } else if !interval.needsTimerPrecision, let napActivity {
            ProcessInfo.processInfo.endActivity(napActivity)
            self.napActivity = nil
        }
        runTask = Task { await run() }
    }

    /// Ticks on fixed deadlines so sampling time and timer slack don't stretch the period
    /// (sleeping a full interval after each ~15 ms sample made 250 ms average 290 ms).
    private func run() async {
        let clock = ContinuousClock()
        var deadline = clock.now
        while !Task.isCancelled {
            sample()
            deadline += interval.duration
            if deadline < clock.now { deadline = clock.now } // fell behind or woke from sleep: don't burst
            try? await Task.sleep(until: deadline, tolerance: interval.duration / 20, clock: clock)
        }
    }

    private func sample() {
        let battery = BatteryCollector.sample()
        let socPower = soc?.sample()
        let pids = ProcessList.allPIDs()
        let current = coalitions.snapshot(pids: pids)
        let rusage = Dictionary(pids.compactMap(RusageCollector.sample).map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        let cpuTicks = LoadCollector.cpuTicks()
        defer {
            previousCoalitions = current
            previousBattery = battery
            previousRusage = rusage
            previousCPU = cpuTicks
        }
        guard let previous = previousCoalitions else { return }
        tick += 1
        let seconds = MachTime.seconds(ticks: current.takenAt - previous.takenAt)
        log.debug("tick \(self.tick) dt \(seconds, format: .fixed(precision: 3)) s")

        // Coalitions with the same display name (e.g. two Python apps) are merged.
        var byName: [String: (watts: Double, cpu: Double, pids: [pid_t])] = [:]
        for (id, after) in current.usage {
            guard let before = previous.usage[id] else { continue }
            let rates = CoalitionRates.between(before, after, seconds: seconds)
            let members = (current.members[id] ?? []).sorted()
            let name: String
            if let cached = coalitionNames[id], cached.members == members {
                name = cached.name
            } else {
                name = ProcessList.displayName(forPaths: members.compactMap(ProcessList.path)) ?? "coalition \(id)"
                coalitionNames[id] = (members, name)
            }
            byName[name, default: (0, 0, [])].watts += rates.watts + rates.gpuWatts + rates.aneWatts
            byName[name]!.cpu += rates.cpuCores * 100
            byName[name]!.pids += members
        }

        coalitionNames = coalitionNames.filter { current.members[$0.key] != nil }

        let historyLength = interval.historyLength
        for (name, entry) in byName {
            appHistory[name, default: RingBuffer(capacity: historyLength)].append(entry.watts)
            appLastSeen[name] = tick
        }
        for (name, seen) in appLastSeen where tick - seen > historyLength {
            appHistory[name] = nil
            appLastSeen[name] = nil
        }

        load.append(cpu: previousCPU.flatMap { before in cpuTicks.flatMap { CPULoad.between(before, $0) } },
                    memory: LoadCollector.memoryPressure())

        // Rank running apps by their smoothed watts; the top-10 list changes only by a clear margin.
        appWatts.update(byName.mapValues(\.watts), seconds: seconds)
        let liveWatts = appWatts.values.filter { byName[$0.key] != nil }
        let rankedNames = topApps.select(from: liveWatts)

        var groups: [String: [String: ServiceGroup]] = [:]
        for name in rankedNames {
            groups[name] = serviceGroups(pids: byName[name]?.pids ?? [], rusage: rusage, seconds: seconds)
        }
        serviceWatts.update(Dictionary(groups.flatMap { app, services in
            services.map { (Self.serviceKey(app: app, service: $0.key), $0.value.watts) }
        }, uniquingKeysWith: +), seconds: seconds)

        let apps = rankedNames.compactMap { name -> WidgetSnapshot.App? in
            guard let entry = byName[name] else { return nil }
            let watts = liveWatts[name] ?? entry.watts
            return WidgetSnapshot.App(
                name: name,
                watts: watts,
                cpuPercent: entry.cpu,
                history: appHistory[name]?.values ?? [],
                services: services(for: name, groups: groups[name] ?? [:], appWatts: watts)
            )
        }
        let liveIdentities = Set(rusage.values.map(\.identity))
        serviceNames = serviceNames.filter { liveIdentities.contains($0.key) }

        // Below 30 s the gauge has not ticked between samples, so use the SMC's live reading.
        let gaugeWatts = previousBattery.flatMap { before in battery.flatMap { BatterySample.averageSystemWatts(from: before, to: $0) } }
            ?? battery?.systemWatts
        let systemWatts = (interval.usesLiveSystemPower ? smc?.systemWatts() : nil) ?? gaugeWatts
        if let systemWatts { systemHistory.append(systemWatts) }

        if let before = previousBattery, let battery {
            sessionBatteryWattHours += BatterySample.energyWattHours(from: before, to: battery, seconds: seconds)
        }

        snapshot = WidgetSnapshot(
            takenAt: .now,
            systemWatts: systemWatts,
            socWatts: socPower?.socWatts,
            batteryPercent: battery?.percent,
            onBattery: !(battery?.externalConnected ?? true),
            systemHistory: systemHistory.values,
            topApps: apps,
            battery: battery.map { battery in
                WidgetSnapshot.Battery(
                    percent: battery.percent,
                    isCharging: battery.isCharging,
                    externalConnected: battery.externalConnected,
                    watts: battery.signedBatteryWatts,
                    minutesLeft: battery.isCharging ? battery.timeToFullMinutes : battery.timeRemainingMinutes,
                    healthPercent: battery.maxCapacityPercent,
                    cycleCount: battery.cycleCount,
                    temperatureC: battery.temperatureC > 0 ? battery.temperatureC : nil,
                    sessionWattHours: sessionBatteryWattHours
                )
            },
            accessories: currentAccessories()
        )
        publish()
    }

    private struct ServiceGroup {
        var count = 0
        var watts = 0.0
        var cpuPercent = 0.0
    }

    private static func serviceKey(app: String, service: String) -> String { "\(app)\u{1F}\(service)" }

    /// Raw per-service totals inside one app, from rusage (same-user processes only).
    private func serviceGroups(pids: [pid_t], rusage: [pid_t: ProcessUsage], seconds: Double) -> [String: ServiceGroup] {
        var groups: [String: ServiceGroup] = [:]
        for pid in pids {
            guard let after = rusage[pid], let before = previousRusage[pid],
                  let rates = ProcessRates.between(before, after, seconds: seconds) else { continue }
            let name = serviceNames[after.identity] ?? {
                let resolved = ProcessList.serviceName(arguments: ProcessList.arguments(pid: pid) ?? [],
                                                       executablePath: ProcessList.path(pid: pid))
                serviceNames[after.identity] = resolved
                return resolved
            }()
            groups[name, default: ServiceGroup()].count += 1
            groups[name]!.watts += rates.watts
            groups[name]!.cpuPercent += rates.cpuCores * 100
        }
        return groups
    }

    /// The breakdown shown under one app, using smoothed service watts. Each group is spread back
    /// over its processes so `groupServices` keeps the counts; "other" is what the services leave
    /// of the app's smoothed watts.
    private func services(for appName: String, groups: [String: ServiceGroup], appWatts: Double) -> [WidgetSnapshot.Service] {
        let processes = groups.flatMap { name, group -> [(name: String, watts: Double, cpuPercent: Double)] in
            let watts = serviceWatts.values[Self.serviceKey(app: appName, service: name)] ?? group.watts
            let count = Double(max(group.count, 1))
            return Array(repeating: (name, watts / count, group.cpuPercent / count), count: group.count)
        }
        let services = WidgetSnapshot.groupServices(processes, coalitionWatts: appWatts, limit: servicesPerApp)
        // A single-process app needs no breakdown.
        if services.count == 1, services[0].name == appName || services[0].count == 1 { return [] }
        return services
    }

    private func currentAccessories() -> [AccessoryBattery] {
        if Date.now.timeIntervalSince(lastAccessoryRead) >= accessoryInterval {
            accessories = AccessoryCollector.sample()
            lastAccessoryRead = .now
        }
        return accessories
    }

    /// The popover follows every sample; the widget's file is rewritten at most every 10 s.
    private func publish() {
        guard let snapshot else { return }
        guard Date.now.timeIntervalSince(lastSnapshotWrite) >= snapshotWriteInterval else { return }
        do {
            try snapshot.write()
            lastSnapshotWrite = .now
            if Date.now.timeIntervalSince(lastWidgetReload) > 60 {
                WidgetCenter.shared.reloadAllTimelines()
                lastWidgetReload = .now
            }
            status = "Updated \(snapshot.takenAt.formatted(date: .omitted, time: .standard))"
        } catch {
            status = "Snapshot write failed: \(error.localizedDescription)"
        }
    }

    private func requestNotifications() async {
        let center = UNUserNotificationCenter.current()
        do {
            _ = try await center.requestAuthorization(options: [.alert, .sound])
        } catch {
            status = "Notifications unavailable: \(error.localizedDescription)"
        }
    }
}
