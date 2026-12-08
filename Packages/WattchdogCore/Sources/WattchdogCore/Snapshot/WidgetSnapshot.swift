import Foundation

/// What the agent hands to the widget. Written by the (unsandboxed) agent, read by the
/// sandboxed widget through a read-only home-relative file exception.
public struct WidgetSnapshot: Codable, Sendable, Equatable {
    /// A process group inside an app, e.g. "claude ×6" inside Terminal.
    public struct Service: Codable, Sendable, Equatable {
        public var name: String
        /// Processes folded into this row; 0 for the unattributed remainder.
        public var count: Int
        public var watts: Double
        public var cpuPercent: Double

        public init(name: String, count: Int, watts: Double, cpuPercent: Double) {
            self.name = name
            self.count = count
            self.watts = watts
            self.cpuPercent = cpuPercent
        }
    }

    public struct App: Codable, Sendable, Equatable {
        public var name: String
        public var watts: Double
        public var cpuPercent: Double
        /// Recent watts, oldest first.
        public var history: [Double]
        public var services: [Service]

        public init(name: String, watts: Double, cpuPercent: Double, history: [Double] = [], services: [Service] = []) {
            self.name = name
            self.watts = watts
            self.cpuPercent = cpuPercent
            self.history = history
            self.services = services
        }
    }

    /// Battery detail beyond the header's percent. Optional so an older snapshot.json still decodes.
    public struct Battery: Codable, Sendable, Equatable {
        public var percent: Int
        public var isCharging: Bool
        public var externalConnected: Bool
        /// Power into the battery: negative while discharging.
        public var watts: Double
        /// Minutes to empty (discharging) or to full (charging).
        public var minutesLeft: Int?
        public var healthPercent: Double?
        public var cycleCount: Int?
        public var temperatureC: Double?
        /// Net energy into the battery since the agent started: negative after draining.
        public var sessionWattHours: Double?

        public init(percent: Int, isCharging: Bool, externalConnected: Bool, watts: Double, minutesLeft: Int? = nil,
                    healthPercent: Double? = nil, cycleCount: Int? = nil, temperatureC: Double? = nil,
                    sessionWattHours: Double? = nil) {
            self.percent = percent
            self.isCharging = isCharging
            self.externalConnected = externalConnected
            self.watts = watts
            self.minutesLeft = minutesLeft
            self.healthPercent = healthPercent
            self.cycleCount = cycleCount
            self.temperatureC = temperatureC
            self.sessionWattHours = sessionWattHours
        }

        /// "1h 54m remaining", "40m to full", "charged", "not charging" or nil.
        public var timeText: String? {
            if !isCharging, externalConnected { return percent >= 100 ? "charged" : "not charging" }
            guard let minutesLeft else { return nil }
            let duration = minutesLeft >= 60 ? "\(minutesLeft / 60)h \(minutesLeft % 60)m" : "\(minutesLeft)m"
            return isCharging ? "\(duration) to full" : "\(duration) remaining"
        }
    }

    public var takenAt: Date
    public var systemWatts: Double?
    public var socWatts: Double?
    public var batteryPercent: Int?
    public var onBattery: Bool
    /// Recent system watts, oldest first.
    public var systemHistory: [Double]
    public var topApps: [App]
    public var battery: Battery?
    /// Bluetooth accessory batteries, sorted by name.
    public var accessories: [AccessoryBattery]?

    public init(takenAt: Date, systemWatts: Double?, socWatts: Double?, batteryPercent: Int?, onBattery: Bool,
                systemHistory: [Double] = [], topApps: [App], battery: Battery? = nil,
                accessories: [AccessoryBattery]? = nil) {
        self.takenAt = takenAt
        self.systemWatts = systemWatts
        self.socWatts = socWatts
        self.batteryPercent = batteryPercent
        self.onBattery = onBattery
        self.systemHistory = systemHistory
        self.topApps = topApps
        self.battery = battery
        self.accessories = accessories
    }

    // MARK: Display rows

    public struct DisplayRow: Identifiable, Sendable {
        public enum Kind: Sendable {
            case app(App)
            case service(Service, isLast: Bool)
        }

        public var id: String
        public var kind: Kind
    }

    /// Flattens apps and their services into at most `budget` rows, giving each app up to
    /// `maxServices` service rows in rank order.
    ///
    /// With `appsFirst`, every app that fits gets its row before any service does; services then
    /// share the rows left over, in rank order.
    public func rows(budget: Int, maxServices: Int, appsFirst: Bool = false) -> [DisplayRow] {
        let apps = appsFirst ? Array(topApps.prefix(max(budget, 0))) : topApps
        var spare = budget - apps.count
        var rows: [DisplayRow] = []
        for app in apps where rows.count < budget {
            rows.append(DisplayRow(id: "app:\(app.name)", kind: .app(app)))
            let room = appsFirst ? spare : budget - rows.count
            let shown = max(min(maxServices, room, app.services.count), 0)
            spare -= shown
            for (index, service) in app.services.prefix(shown).enumerated() {
                rows.append(DisplayRow(id: "svc:\(app.name):\(service.name)", kind: .service(service, isLast: index == shown - 1)))
            }
        }
        return rows
    }

    /// Folds processes into named services, largest first. Beyond `limit` they collapse into
    /// "+N more"; coalition energy not covered by readable processes becomes "other".
    public static func groupServices(_ processes: [(name: String, watts: Double, cpuPercent: Double)],
                                     coalitionWatts: Double, limit: Int) -> [Service] {
        var groups: [String: Service] = [:]
        for process in processes {
            groups[process.name, default: Service(name: process.name, count: 0, watts: 0, cpuPercent: 0)].count += 1
            groups[process.name]!.watts += process.watts
            groups[process.name]!.cpuPercent += process.cpuPercent
        }
        guard !groups.isEmpty else { return [] } // nothing readable (e.g. root-owned), so no breakdown
        let sorted = groups.values.sorted { ($0.watts, $0.cpuPercent, $0.name) > ($1.watts, $1.cpuPercent, $1.name) }
        let attributed = sorted.reduce(0) { $0 + $1.watts }

        // Negligible groups (under 5 mW) fold into "+N more" even when under the limit.
        var services = Array(sorted.filter { $0.watts >= 0.005 }.prefix(limit))
        let rest = sorted.filter { candidate in !services.contains { $0.name == candidate.name } }
        if !rest.isEmpty {
            services.append(Service(name: "+\(rest.count) more", count: rest.reduce(0) { $0 + $1.count },
                                    watts: rest.reduce(0) { $0 + $1.watts }, cpuPercent: rest.reduce(0) { $0 + $1.cpuPercent }))
        }
        let unattributed = coalitionWatts - attributed
        if unattributed > 0.05, unattributed > coalitionWatts * 0.1 {
            services.append(Service(name: "other", count: 0, watts: unattributed, cpuPercent: 0))
        }
        return services
    }

    public static let preview = WidgetSnapshot(
        takenAt: .now, systemWatts: 9.0, socWatts: 4.5, batteryPercent: 62, onBattery: true,
        systemHistory: [7, 8, 7.5, 9, 11, 10, 9, 8.5, 9],
        topApps: [
            App(name: "Terminal", watts: 2.0, cpuPercent: 76, history: [1.2, 1.8, 2.4, 2.0, 1.9, 2.0],
                services: [Service(name: "claude", count: 6, watts: 1.2, cpuPercent: 40),
                           Service(name: "mc", count: 1, watts: 0.4, cpuPercent: 15)]),
            App(name: "Mail", watts: 0.4, cpuPercent: 12, history: [0.1, 0.3, 0.5, 0.4]),
        ],
        battery: Battery(percent: 62, isCharging: false, externalConnected: false, watts: -9.0, minutesLeft: 234,
                         healthPercent: 84, cycleCount: 220, temperatureC: 33.6, sessionWattHours: -4.2),
        accessories: [AccessoryBattery(name: "Magic Keyboard", percent: 67),
                      AccessoryBattery(name: "AirPods Pro", percent: 100, isCharging: true, isCharged: true)]
    )

    // MARK: Storage

    /// `~/Library/Application Support/Wattchdog`, resolved against the real home directory
    /// because a sandboxed process's NSHomeDirectory points into its container.
    public static var directory: URL {
        realHomeDirectory().appending(path: "Library/Application Support/Wattchdog", directoryHint: .isDirectory)
    }

    public static var fileURL: URL { directory.appending(path: "snapshot.json") }

    public func write(to url: URL = WidgetSnapshot.fileURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    public static func load(from url: URL = WidgetSnapshot.fileURL) -> Result<WidgetSnapshot, Error> {
        Result {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(WidgetSnapshot.self, from: Data(contentsOf: url))
        }
    }

    static func realHomeDirectory() -> URL {
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: directory), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }
}
