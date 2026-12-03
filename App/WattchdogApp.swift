import SwiftUI
import WattchdogCore

@main
struct WattchdogApp: App {
    @State private var monitor = Monitor()

    var body: some Scene {
        MenuBarExtra {
            MonitorPanel(monitor: monitor)
        } label: {
            Text(monitor.menuBarTitle)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
        }
        .menuBarExtraStyle(.window)
    }
}

struct MonitorPanel: View {
    let monitor: Monitor

    /// Tallest the tree gets at this row budget (graphs, full battery block, 10 apps, long names),
    /// measured with ImageRenderer at 445 pt. Fixing the tree to this height keeps the panel from
    /// resizing on every sample, so the controls below it stay put. Re-measure after layout changes.
    private static let treeHeight: CGFloat = 450
    /// Lines for battery, accessories, apps and services together. Every one of the top 10 apps
    /// gets a line; services share what is left.
    private static let rowBudget = 27

    var body: some View {
        GlassEffectContainer {
            VStack(alignment: .leading, spacing: 8) {
                Group {
                    if let snapshot = monitor.snapshot {
                        PowerTree(snapshot: snapshot, rowBudget: Self.rowBudget, maxServices: 2, sparkWidth: 60,
                                  batteryDetail: .full(maxAccessories: 8), appsFirst: true) {
                            SystemGraphs(history: monitor.load)
                        }
                    } else {
                        Text("Collecting the first sample…").font(.callout)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: Self.treeHeight, maxHeight: Self.treeHeight, alignment: .topLeading)
                .clipped()
                Divider()
                HStack(spacing: 6) {
                    Text("sample").font(.system(size: 9)).foregroundStyle(.secondary)
                    Picker("Sample every", selection: Binding(get: { monitor.interval }, set: { monitor.setInterval($0) })) {
                        ForEach(SampleInterval.allCases) { interval in
                            Text(interval.label).tag(interval)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.mini)
                }
                .fontDesign(.monospaced)
                HStack {
                    Text(monitor.status)
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(monitor.status)
                    Spacer(minLength: 6)
                    Button("Quit") { NSApplication.shared.terminate(nil) }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                }
                .fontDesign(.monospaced)
            }
            .padding(12)
            .frame(width: 320)
            .glassEffect(.clear, in: .rect(cornerRadius: 18))
        }
        .padding(6)
    }
}
