import SwiftUI
import WattchdogCore

enum Phosphor {
    static let line = Color(red: 0.36, green: 0.95, blue: 0.58)
    static let value = Color(red: 0.55, green: 0.98, blue: 0.70)
    static let drain = Color(red: 1.0, green: 0.66, blue: 0.42)
}

/// Translucent glass backing: a thin blur with a faint dark tint and a hairline edge.
struct GlassBacking: View {
    var cornerRadius: CGFloat = 0

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).opacity(0.15)
            Color.black.opacity(0.03)
        }
        .overlay {
            if cornerRadius > 0 {
                RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
            }
        }
    }
}

/// Area-filled sparkline scaled to its own peak, oldest value on the left.
struct Sparkline: View {
    let values: [Double]
    var color: Color = Phosphor.line

    var body: some View {
        Canvas { context, size in
            guard values.count > 1 else { return }
            let peak = max(values.max() ?? 0, 0.0001)
            let step = size.width / CGFloat(values.count - 1)
            var line = Path()
            for (index, value) in values.enumerated() {
                let point = CGPoint(x: CGFloat(index) * step,
                                    y: size.height - 0.5 - CGFloat(value / peak) * (size.height - 1))
                index == 0 ? line.move(to: point) : line.addLine(to: point)
            }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(
                Gradient(colors: [color.opacity(0.35), color.opacity(0)]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
        }
    }
}

/// How much battery detail a PowerTree shows above the apps.
enum BatteryDetail {
    /// Only the header's "bat N%".
    case none
    /// One line: percent, time left, temperature and battery power.
    case compact
    /// The compact line, then health, cycles and session energy, then up to N accessories.
    case full(maxAccessories: Int)
}

/// Compact terminal-style view: system draw with sparkline, battery and accessories, then apps
/// (with sparklines) and their services as tree rows.
struct PowerTree<BelowHeader: View>: View {
    let snapshot: WidgetSnapshot
    var rowBudget: Int
    var maxServices: Int
    var sparkWidth: CGFloat
    var batteryDetail: BatteryDetail
    /// Give every app a row before any service gets one (see `WidgetSnapshot.rows`).
    var appsFirst: Bool
    /// Extra content between the header and the battery block, such as the popover's load graphs.
    let belowHeader: BelowHeader

    init(snapshot: WidgetSnapshot, rowBudget: Int, maxServices: Int, sparkWidth: CGFloat = 44,
         batteryDetail: BatteryDetail = .none, appsFirst: Bool = false,
         @ViewBuilder belowHeader: () -> BelowHeader) {
        self.snapshot = snapshot
        self.rowBudget = rowBudget
        self.maxServices = maxServices
        self.sparkWidth = sparkWidth
        self.batteryDetail = batteryDetail
        self.appsFirst = appsFirst
        self.belowHeader = belowHeader()
    }

    private var battery: WidgetSnapshot.Battery? {
        if case .none = batteryDetail { return nil }
        return snapshot.battery
    }

    private var accessories: [AccessoryBattery] {
        guard battery != nil || snapshot.batteryPercent == nil, // desktops have accessories but no battery
              case .full(let limit) = batteryDetail else { return [] }
        return Array((snapshot.accessories ?? []).prefix(limit))
    }

    /// Rows the battery block takes from the app budget.
    private var batteryRows: Int {
        guard battery != nil else { return accessories.count }
        if case .full = batteryDetail { return 2 + accessories.count }
        return 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            header
            belowHeader
            if let battery { batteryBlock(battery) } else if !accessories.isEmpty { accessoryRows }
            ForEach(snapshot.rows(budget: max(rowBudget - batteryRows, 0), maxServices: maxServices,
                                  appsFirst: appsFirst)) { row in
                switch row.kind {
                case .app(let app): appRow(app)
                case .service(let service, let isLast): serviceRow(service, isLast: isLast)
                }
            }
        }
        .fontDesign(.monospaced)
        .lineLimit(1)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .center, spacing: 5) {
                Text("pwr").foregroundStyle(.secondary)
                Text(snapshot.systemWatts.map { String(format: "%.1fW", $0) } ?? "--.-W")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Phosphor.value)
                    .widgetAccentable()
                    .fixedSize()
                Sparkline(values: snapshot.systemHistory)
                    .frame(height: 13)
                    .widgetAccentable()
                if battery == nil, let percent = snapshot.batteryPercent {
                    Text("bat \(percent)%\(snapshot.onBattery ? "" : "+")")
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .font(.system(size: 9.5))
            HStack(spacing: 0) {
                if let system = snapshot.systemWatts, let chip = snapshot.socWatts {
                    Text(String(format: "soc %.1f  rest %.1f  ", chip, max(system - chip, 0)))
                }
                Text(snapshot.takenAt, style: .relative)
            }
            .font(.system(size: 8.5))
            .foregroundStyle(.tertiary)
            .padding(.bottom, 2)
        }
    }

    @ViewBuilder private func batteryBlock(_ battery: WidgetSnapshot.Battery) -> some View {
        HStack(spacing: 4) {
            Text("bat \(battery.percent)%" + (battery.timeText.map { "  \($0)" } ?? ""))
                .frame(maxWidth: .infinity, alignment: .leading)
            if let temperature = battery.temperatureC {
                Text(String(format: "%.0f°C", temperature))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            Text(String(format: "%+.2fW", battery.watts))
                .foregroundStyle(battery.watts < 0 ? Phosphor.drain : Phosphor.value)
                .widgetAccentable()
                .fixedSize()
        }
        .font(.system(size: 10, weight: .medium))
        if case .full = batteryDetail {
            Text([battery.healthPercent.map { String(format: "health %.0f%%", $0) },
                  battery.cycleCount.map { "\($0) cycles" },
                  battery.sessionWattHours.map { String(format: "%+.2f Wh this session", $0) }]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
            accessoryRows
        }
    }

    private var accessoryRows: some View {
        ForEach(Array(accessories.enumerated()), id: \.offset) { index, accessory in
            HStack(spacing: 4) {
                Text("\(index == accessories.count - 1 ? "└" : "├") \(accessory.name)")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(accessory.percent)%" + (accessory.state.map { " \($0)" } ?? ""))
                    .foregroundStyle(accessory.percent <= 20 && !accessory.isCharging ? AnyShapeStyle(Phosphor.drain)
                                                                                     : AnyShapeStyle(.secondary))
                    .fixedSize()
            }
            .font(.system(size: 9))
            .foregroundStyle(.secondary)
        }
    }

    private func appRow(_ app: WidgetSnapshot.App) -> some View {
        HStack(spacing: 4) {
            Text(app.name)
                .frame(maxWidth: .infinity, alignment: .leading)
            Sparkline(values: app.history)
                .frame(width: sparkWidth, height: 9)
                .widgetAccentable()
            Text(String(format: "%5.2f", app.watts))
                .foregroundStyle(Phosphor.value)
                .frame(width: 34, alignment: .trailing)
        }
        .font(.system(size: 10, weight: .medium))
    }

    private func serviceRow(_ service: WidgetSnapshot.Service, isLast: Bool) -> some View {
        HStack(spacing: 4) {
            Text("\(isLast ? "└" : "├") \(service.name)\(service.count > 1 ? " ×\(service.count)" : "")")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(String(format: "%5.2f", service.watts))
                .frame(width: 34, alignment: .trailing)
        }
        .font(.system(size: 9))
        .foregroundStyle(.secondary)
    }
}

extension PowerTree where BelowHeader == EmptyView {
    init(snapshot: WidgetSnapshot, rowBudget: Int, maxServices: Int, sparkWidth: CGFloat = 44,
         batteryDetail: BatteryDetail = .none, appsFirst: Bool = false) {
        self.init(snapshot: snapshot, rowBudget: rowBudget, maxServices: maxServices, sparkWidth: sparkWidth,
                  batteryDetail: batteryDetail, appsFirst: appsFirst) { EmptyView() }
    }
}
