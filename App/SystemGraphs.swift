import SwiftUI
import WattchdogCore

/// Recent CPU load and memory pressure for the popover's graphs, oldest first.
struct SystemLoadHistory: Equatable {
    let capacity: Int
    private(set) var cpuUser: RingBuffer
    private(set) var cpuSystem: RingBuffer
    private(set) var memoryPercent: RingBuffer
    private(set) var memoryLevel: RingBuffer
    private(set) var latestCPU: CPULoad?
    private(set) var latestMemory: MemoryPressure?

    init(capacity: Int) {
        self.capacity = capacity
        cpuUser = RingBuffer(capacity: capacity)
        cpuSystem = RingBuffer(capacity: capacity)
        memoryPercent = RingBuffer(capacity: capacity)
        memoryLevel = RingBuffer(capacity: capacity)
    }

    mutating func append(cpu: CPULoad?, memory: MemoryPressure?) {
        if let cpu {
            cpuUser.append(cpu.user)
            cpuSystem.append(cpu.system)
            latestCPU = cpu
        }
        if let memory {
            memoryPercent.append(memory.percent)
            memoryLevel.append(Double(memory.level))
            latestMemory = memory
        }
    }
}

/// CPU load and memory pressure side by side, like the graphs at the foot of Activity Monitor's
/// CPU and Memory tabs. Both use a fixed 0–100% scale rather than scaling to their own peak.
struct SystemGraphs: View {
    let history: SystemLoadHistory
    static let graphHeight: CGFloat = 22
    private static let pressureColors = [Phosphor.line, Color(red: 1.0, green: 0.84, blue: 0.30), Color(red: 1.0, green: 0.36, blue: 0.33)]

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text("cpu").foregroundStyle(.secondary)
                    Text(history.latestCPU.map { String(format: "%3.0f%%", $0.total * 100) } ?? " --%")
                        .foregroundStyle(Phosphor.value)
                    Spacer(minLength: 0)
                    if let cpu = history.latestCPU {
                        Text(String(format: "usr %.0f sys %.0f", cpu.user * 100, cpu.system * 100))
                            .foregroundStyle(.tertiary)
                    }
                }
                ColumnGraph(capacity: history.capacity,
                            columns: zip(history.cpuSystem.values, history.cpuUser.values).map { system, user in
                                [.init(fraction: system, color: 1), .init(fraction: user, color: 0)]
                            },
                            palette: [Phosphor.line, Phosphor.drain])
                    .frame(height: Self.graphHeight)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text("mem").foregroundStyle(.secondary)
                    Text(history.latestMemory.map { String(format: "%3.0f%%", $0.percent) } ?? " --%")
                        .foregroundStyle(Phosphor.value)
                    Spacer(minLength: 0)
                    if let memory = history.latestMemory {
                        Text(memory.levelName).foregroundStyle(Self.pressureColors[Self.colorIndex(level: memory.level)])
                    }
                }
                ColumnGraph(capacity: history.capacity,
                            columns: zip(history.memoryPercent.values, history.memoryLevel.values).map { percent, level in
                                [.init(fraction: percent / 100, color: Self.colorIndex(level: Int(level)))]
                            },
                            palette: Self.pressureColors)
                    .frame(height: Self.graphHeight)
            }
        }
        .font(.system(size: 9))
        .padding(.vertical, 3)
    }

    private static func colorIndex(level: Int) -> Int {
        switch level {
        case 4: 2
        case 2: 1
        default: 0
        }
    }
}

/// Stacked columns on a fixed 0...1 scale, newest at the right. The graph fills from the right
/// until `capacity` columns have arrived, then scrolls.
struct ColumnGraph: View {
    struct Segment {
        var fraction: Double
        /// Index into `palette`.
        var color: Int
    }

    let capacity: Int
    /// Oldest first; each column's segments stack upward from the baseline.
    let columns: [[Segment]]
    let palette: [Color]

    var body: some View {
        Canvas { context, size in
            let shown = columns.suffix(capacity)
            let step = size.width / CGFloat(max(capacity, 1))
            let start = CGFloat(capacity - shown.count) * step
            var paths = Array(repeating: Path(), count: palette.count)
            for (index, column) in shown.enumerated() {
                var top = size.height
                for segment in column where palette.indices.contains(segment.color) {
                    let height = CGFloat(min(max(segment.fraction, 0), 1)) * size.height
                    guard height > 0 else { continue }
                    paths[segment.color].addRect(CGRect(x: start + CGFloat(index) * step, y: top - height,
                                                        width: step, height: height))
                    top -= height
                }
            }
            for (index, path) in paths.enumerated() {
                context.fill(path, with: .color(palette[index].opacity(0.8)))
            }
        }
        .background(RoundedRectangle(cornerRadius: 2).fill(.white.opacity(0.05)))
        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.15)).frame(height: 0.5) }
    }
}
