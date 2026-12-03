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

    /// Tallest the tree gets at this row budget (30 rows, full battery block, long names),
    /// measured with ImageRenderer. Fixing the tree to this height keeps the panel from
    /// resizing on every sample, so the controls below it stay put.
    private static let treeHeight: CGFloat = 440

    var body: some View {
        GlassEffectContainer {
            VStack(alignment: .leading, spacing: 8) {
                Group {
                    if let snapshot = monitor.snapshot {
                        PowerTree(snapshot: snapshot, rowBudget: 30, maxServices: 4, sparkWidth: 60,
                                  batteryDetail: .full(maxAccessories: 8))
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
