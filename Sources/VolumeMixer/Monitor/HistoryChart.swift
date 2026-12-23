import SwiftUI

enum ChartColor {
    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        func ns(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { appearance in
            ns(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        })
    }
    static let first = dynamic(0x257DE0, 0x338CED)
    static let second = dynamic(0xF47230, 0xE76624)
    static let all = [first, second]
}

private struct SeriesPath {
    let range: ClosedRange<Double>

    func points(_ values: [Double], in size: CGSize) -> [CGPoint] {
        let step = size.width / CGFloat(History.capacity - 1)
        let span = max(range.upperBound - range.lowerBound, .ulpOfOne)
        // Newest value sits on the right edge; a short history leaves the left side empty.
        return values.enumerated().map { i, value in
            let fraction = min(max((value - range.lowerBound) / span, 0), 1)
            return CGPoint(x: size.width - CGFloat(values.count - 1 - i) * step,
                           y: size.height - 1 - CGFloat(fraction) * (size.height - 2))
        }
    }

    func draw(_ series: [[Double]], lineWidth: CGFloat, in context: GraphicsContext, size: CGSize) {
        for (i, values) in series.enumerated() where values.count > 1 {
            let points = points(values, in: size), color = ChartColor.all[i % ChartColor.all.count]
            var line = Path()
            line.addLines(points)
            if series.count == 1 {
                var area = line
                area.addLine(to: CGPoint(x: points.last!.x, y: size.height))
                area.addLine(to: CGPoint(x: points.first!.x, y: size.height))
                area.closeSubpath()
                context.fill(area, with: .color(color.opacity(0.14)))
            }
            context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
        }
    }
}

struct Sparkline: View {
    let series: [[Double]]
    let range: ClosedRange<Double>

    var body: some View {
        Canvas { context, size in
            SeriesPath(range: range).draw(series, lineWidth: 1.5, in: context, size: size)
        }
        .accessibilityHidden(true)
    }
}

/// Which point of the open chart the mouse is over (samples back from the newest one).
final class ChartHover: ObservableObject {
    static let shared = ChartHover()
    @Published var age: Int?
}

/// Two-minute history with a readout under the mouse.
struct HistoryChart: View {
    let series: [[Double]]
    let labels: [String]
    let range: ClosedRange<Double>
    let format: (Double) -> String
    @ObservedObject private var hover = ChartHover.shared

    init(series: [[Double]], labels: [String], range: ClosedRange<Double>, format: @escaping (Double) -> String) {
        self.series = series
        self.labels = labels
        self.range = range
        self.format = format
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                if series.count > 1 || hoverIndex != nil {
                    ForEach(Array(series.indices), id: \.self) { i in
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 1).fill(ChartColor.all[i]).frame(width: 10, height: 2)
                            Text(readout(i))
                        }
                    }
                }
                Spacer(minLength: 0)
                Text(hoverIndex == nil ? L("近 2 分钟 · 上限 \(format(range.upperBound))", "Last 2 min · max \(format(range.upperBound))") : timeText)
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(height: 13)

            GeometryReader { proxy in
                Canvas { context, size in
                    for y in [0.5, size.height / 2, size.height - 0.5] {
                        var grid = Path()
                        grid.move(to: CGPoint(x: 0, y: y))
                        grid.addLine(to: CGPoint(x: size.width, y: y))
                        context.stroke(grid, with: .color(.secondary.opacity(0.18)), lineWidth: 0.5)
                    }
                    let path = SeriesPath(range: range)
                    path.draw(series, lineWidth: 2, in: context, size: size)
                    if let index = hoverIndex {
                        for (i, values) in series.enumerated() where values.indices.contains(index) {
                            let point = path.points(values, in: size)[index]
                            if i == 0 {
                                var rule = Path()
                                rule.move(to: CGPoint(x: point.x, y: 0))
                                rule.addLine(to: CGPoint(x: point.x, y: size.height))
                                context.stroke(rule, with: .color(.secondary.opacity(0.6)), lineWidth: 1)
                            }
                            let dot = CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)
                            context.fill(Path(ellipseIn: dot.insetBy(dx: -1.5, dy: -1.5)), with: .color(Color(nsColor: .windowBackgroundColor)))
                            context.fill(Path(ellipseIn: dot), with: .color(ChartColor.all[i]))
                        }
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point):
                        let step = proxy.size.width / CGFloat(History.capacity - 1)
                        hover.age = Int(((proxy.size.width - point.x) / step).rounded())
                    case .ended:
                        hover.age = nil
                    }
                }
            }
            .frame(height: 56)
        }
    }

    private var count: Int { series.first?.count ?? 0 }
    private var hoverIndex: Int? {
        guard let age = hover.age, age >= 0, age < count else { return nil }
        return count - 1 - age
    }
    private var timeText: String {
        let seconds = (hover.age ?? 0) * Int(SystemMonitor.interval)
        return seconds == 0 ? L("现在", "Now") : L("\(seconds) 秒前", "\(seconds) s ago")
    }
    private func readout(_ i: Int) -> String {
        guard let index = hoverIndex ?? (count > 0 ? count - 1 : nil), series[i].indices.contains(index) else { return labels[i] }
        return "\(labels[i]) \(format(series[i][index]))"
    }
}
