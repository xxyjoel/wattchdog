import SwiftUI
import WattchdogCore
import WidgetKit

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
    let problem: String?
}

struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        SnapshotEntry(date: .now, snapshot: .preview, problem: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : currentEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        completion(Timeline(entries: [currentEntry()], policy: .after(.now.addingTimeInterval(15 * 60))))
    }

    private func currentEntry() -> SnapshotEntry {
        switch WidgetSnapshot.load() {
        case .success(let snapshot):
            SnapshotEntry(date: .now, snapshot: snapshot, problem: nil)
        case .failure(let error):
            SnapshotEntry(date: .now, snapshot: nil, problem: (error as NSError).localizedDescription)
        }
    }
}

struct WattchdogWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry

    var body: some View {
        content
            .fontDesign(.monospaced)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(10)
    }

    @ViewBuilder private var content: some View {
        if let snapshot = entry.snapshot {
            switch family {
            case .systemSmall:
                PowerTree(snapshot: snapshot, rowBudget: 7, maxServices: 1, sparkWidth: 26)
            case .systemLarge:
                PowerTree(snapshot: snapshot, rowBudget: 21, maxServices: 3, sparkWidth: 64,
                          batteryDetail: .full(maxAccessories: 4))
            default:
                PowerTree(snapshot: snapshot, rowBudget: 8, maxServices: 2, sparkWidth: 56,
                          batteryDetail: .compact)
            }
        } else {
            VStack(alignment: .leading, spacing: 3) {
                Text("$ wattchdog").foregroundStyle(.secondary)
                Text("waiting for menu bar agent_")
                if let problem = entry.problem {
                    Text("err: \(problem)").foregroundStyle(.secondary).lineLimit(4)
                }
            }
            .font(.system(size: 9.5))
        }
    }
}

struct WattchdogWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "WattchdogWidget", provider: SnapshotProvider()) { entry in
            WattchdogWidgetView(entry: entry)
                .containerBackground(for: .widget) { GlassBacking() }
        }
        .configurationDisplayName("Wattchdog")
        .description("Power draw and the apps using the most.")
        .contentMarginsDisabled()
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct WattchdogWidgetBundle: WidgetBundle {
    var body: some Widget { WattchdogWidget() }
}
