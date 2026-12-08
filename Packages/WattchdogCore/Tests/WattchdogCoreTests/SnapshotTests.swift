import Foundation
import Testing
@testable import WattchdogCore

@Test func ringBufferKeepsNewest() {
    var buffer = RingBuffer(capacity: 3)
    for value in 1...5 { buffer.append(Double(value)) }
    #expect(buffer.values == [3, 4, 5])
}

@Test func parseProcArgsReadsArgv() {
    var bytes: [UInt8] = [2, 0, 0, 0]
    bytes += Array("/usr/bin/python3".utf8) + [0, 0, 0]
    bytes += Array("python3".utf8) + [0] + Array("-m".utf8) + [0] + Array("ENV=1".utf8) + [0]
    #expect(ProcessList.parseProcArgs(bytes) == ["python3", "-m"])
}

@Test func serviceNames() {
    #expect(ProcessList.serviceName(arguments: ["claude", "--resume", "abc"], executablePath: nil) == "claude")
    #expect(ProcessList.serviceName(arguments: ["/Users/x/.local/share/claude/versions/2.1.300"],
                                    executablePath: "/Users/x/.local/share/claude/versions/2.1.300") == "claude")
    #expect(ProcessList.serviceName(arguments: ["node", "/opt/homebrew/bin/mc"], executablePath: nil) == "mc")
    #expect(ProcessList.serviceName(arguments: ["node", "dist/index.js"], executablePath: nil) == "dist/index.js")
    #expect(ProcessList.serviceName(arguments: ["/opt/homebrew/.../Python", "-m", "myapp.cli", "supervisor"],
                                    executablePath: nil) == "myapp.cli supervisor")
    #expect(ProcessList.serviceName(arguments: ["/repo/.venv/bin/python3", "/repo/.venv/bin/pytest", "-q", "-m", "not integration"],
                                    executablePath: nil) == "pytest")
    #expect(ProcessList.serviceName(arguments: ["-zsh"], executablePath: nil) == "zsh")
    #expect(ProcessList.serviceName(arguments: [], executablePath: "/usr/libexec/trustd") == "trustd")
}

@Test func serviceNamesNeverShowInlineCode() {
    func name(_ arguments: [String]) -> String { ProcessList.serviceName(arguments: arguments, executablePath: nil) }
    #expect(name(["python3", "-c", "import os; os.system('curl -H \"Authorization: Bearer sk-live-ABC123\" api.example')"])
            == "python3 (inline)")
    #expect(name(["node", "-e", "fetch('https://api.example/v1?token=ghp_SECRET')"]) == "node (inline)")
    #expect(name(["node", "--print", "process.env.TOKEN"]) == "node (inline)")
    #expect(name(["perl", "-E", "say 1"]) == "perl (inline)")
    // Combined flags put the code where a script would be.
    #expect(name(["perl", "-le", "print $ENV{TOKEN}"]) == "perl")
    #expect(name(["python3", "-Bc", "import x; x.run('secret')"]) == "python3")
    // Arguments after the script are never shown; a module's subcommand only if it is a plain word.
    #expect(name(["python3", "script.py", "--password", "pw"]) == "script.py")
    #expect(name(["python3", "-m", "mytool", "key=s3cr3t"]) == "mytool")
    #expect(name(["python3", "-m", "http.server", "8000"]) == "http.server 8000")
    // Long argv[0] values are cut.
    let long = String(repeating: "x", count: 80)
    #expect(name([long]).count == ProcessList.maxNameLength)
    #expect(name(["Google Chrome Helper (Renderer)"]) == "Google Chrome Helper (Renderer)")
}

@Test func groupServicesFoldsAndAddsRemainder() {
    let processes: [(name: String, watts: Double, cpuPercent: Double)] = [
        ("claude", 0.5, 10), ("claude", 0.7, 12), ("mc", 0.4, 15), ("zsh", 0.01, 0), ("macpow", 0.1, 5),
    ]
    let services = WidgetSnapshot.groupServices(processes, coalitionWatts: 2.5, limit: 2)
    #expect(services.map(\.name) == ["claude", "mc", "+2 more", "other"])
    #expect(services[0].count == 2)
    #expect(abs(services[0].watts - 1.2) < 1e-9)
    #expect(services[2].count == 2)
    #expect(abs(services[3].watts - (2.5 - 1.71)) < 1e-9)
}

@Test func groupServicesHidesUnreadableAndNegligible() {
    #expect(WidgetSnapshot.groupServices([], coalitionWatts: 0.9, limit: 4).isEmpty)

    let services = WidgetSnapshot.groupServices([("Slack Helper", 0.22, 12), ("crashpad", 0.0, 0)],
                                                coalitionWatts: 0.22, limit: 4)
    #expect(services.map(\.name) == ["Slack Helper", "+1 more"])
    #expect(ProcessList.serviceName(arguments: [], executablePath: "/System/Library/Frameworks/Virtualization.framework/Versions/A/XPCServices/com.apple.Virtualization.VirtualMachine.xpc/Contents/MacOS/com.apple.Virtualization.VirtualMachine") == "VM")
}

@Test func rowsRespectBudgetAndMarkLastService() {
    let rows = WidgetSnapshot.preview.rows(budget: 3, maxServices: 3)
    #expect(rows.map(\.id) == ["app:Terminal", "svc:Terminal:claude", "svc:Terminal:mc"])
    if case .service(_, let isLast) = rows[2].kind { #expect(isLast) } else { Issue.record("expected a service row") }

    let wide = WidgetSnapshot.preview.rows(budget: 10, maxServices: 1)
    #expect(wide.map(\.id) == ["app:Terminal", "svc:Terminal:claude", "app:Mail"])
}

@Test func rowsAppsFirstShowsEveryAppBeforeServices() {
    let services = (0..<4).map { WidgetSnapshot.Service(name: "s\($0)", count: 1, watts: 0.1, cpuPercent: 1) }
    let apps = (0..<4).map { WidgetSnapshot.App(name: "a\($0)", watts: 1, cpuPercent: 1, services: services) }
    let snapshot = WidgetSnapshot(takenAt: .now, systemWatts: 5, socWatts: nil, batteryPercent: nil, onBattery: false, topApps: apps)

    // Greedy (the widget's layout): the first app's services crowd out later apps.
    #expect(snapshot.rows(budget: 6, maxServices: 4).map(\.id).filter { $0.hasPrefix("app:") } == ["app:a0", "app:a1"])

    // Apps first: all four apps, then the 2 spare rows go to services in rank order.
    let rows = snapshot.rows(budget: 6, maxServices: 1, appsFirst: true)
    #expect(rows.map(\.id) == ["app:a0", "svc:a0:s0", "app:a1", "svc:a1:s0", "app:a2", "app:a3"])
    #expect(snapshot.rows(budget: 3, maxServices: 2, appsFirst: true).map(\.id) == ["app:a0", "app:a1", "app:a2"])
}

@Test func snapshotWithoutBatteryDetailStillDecodes() throws {
    let legacy = #"{"takenAt":"2026-11-06T10:00:00Z","systemWatts":9,"socWatts":4.5,"batteryPercent":62,"onBattery":true,"systemHistory":[],"topApps":[]}"#
    let url = FileManager.default.temporaryDirectory.appending(path: "wattchdog-legacy-\(UUID()).json")
    try Data(legacy.utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let snapshot = try WidgetSnapshot.load(from: url).get()
    #expect(snapshot.battery == nil)
    #expect(snapshot.accessories == nil)
    #expect(snapshot.batteryPercent == 62)
}

@Test func snapshotRoundTripsBatteryAndAccessories() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "wattchdog-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: url) }
    var snapshot = WidgetSnapshot.preview
    snapshot.takenAt = Date(timeIntervalSince1970: 1_800_000_000)
    try snapshot.write(to: url)
    #expect(try WidgetSnapshot.load(from: url).get() == snapshot)
}

@Test func batteryText() {
    let draining = WidgetSnapshot.Battery(percent: 54, isCharging: false, externalConnected: false, watts: -19.17,
                                          minutesLeft: 114, healthPercent: 83.77, cycleCount: 220)
    #expect(draining.timeText == "1h 54m remaining")

    let charging = WidgetSnapshot.Battery(percent: 80, isCharging: true, externalConnected: true, watts: 30, minutesLeft: 40)
    #expect(charging.timeText == "40m to full")
    #expect(WidgetSnapshot.Battery(percent: 100, isCharging: false, externalConnected: true, watts: 0).timeText == "charged")
    #expect(WidgetSnapshot.Battery(percent: 80, isCharging: false, externalConnected: true, watts: 0).timeText == "not charging")
    #expect(WidgetSnapshot.Battery(percent: 54, isCharging: false, externalConnected: false, watts: -5).timeText == nil)
}

@Test func accessoryFromPowerSourceDescription() {
    let airpods: [String: Any] = ["Type": "Accessory Source", "Name": "Test AirPods Pro", "Is Present": true,
                                  "Current Capacity": 100, "Max Capacity": 100, "Is Charging": true, "Is Charged": true]
    #expect(AccessoryBattery(description: airpods) == AccessoryBattery(name: "Test AirPods Pro", percent: 100,
                                                                       isCharging: true, isCharged: true))
    #expect(AccessoryBattery(description: airpods)?.state == "charged")

    let keyboard: [String: Any] = ["Type": "Accessory Source", "Name": "Magic Keyboard", "Current Capacity": 67]
    #expect(AccessoryBattery(description: keyboard)?.percent == 67)
    #expect(AccessoryBattery(description: keyboard)?.state == nil)

    #expect(AccessoryBattery(description: ["Type": "InternalBattery", "Name": "InternalBattery-0", "Current Capacity": 54]) == nil)
    #expect(AccessoryBattery(description: ["Type": "Accessory Source", "Name": "Gone", "Current Capacity": 5, "Is Present": false]) == nil)
}
