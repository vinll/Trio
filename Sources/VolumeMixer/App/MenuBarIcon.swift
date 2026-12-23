import AppKit

enum MenuBarIcon {
    /// Viewfinder corners around level bars, like the app icon. A template, so the menu bar colors it.
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            for (dx, dy) in [(1, 1), (-1, 1), (1, -1), (-1, -1)] as [(CGFloat, CGFloat)] {
                func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: 9 - x * dx, y: 9 - y * dy) }
                let corner = NSBezierPath()
                corner.move(to: point(7, 3.6))
                corner.line(to: point(7, 4.6))
                corner.curve(to: point(4.6, 7), controlPoint1: point(7, 6), controlPoint2: point(6, 7))
                corner.line(to: point(3.6, 7))
                corner.lineWidth = 1.5
                corner.lineCapStyle = .round
                corner.stroke()
            }
            for (x, height) in [(5.9, 4), (9, 8), (12.1, 5.4)] as [(CGFloat, CGFloat)] {
                NSBezierPath(roundedRect: NSRect(x: x - 0.9, y: 9 - height / 2, width: 1.8, height: height), xRadius: 0.9, yRadius: 0.9).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Trio"
        return image
    }()
}

/// The icon plus the chosen readings. Every value sits right-aligned in a slot as wide as the
/// longest value it can show, so the menu bar doesn't move when the digits change.
struct MenuBarReadout {
    /// One line at normal size, or two small ones stacked.
    private struct Column {
        let lines: [(label: String, value: String)]
        let attributes: [NSAttributedString.Key: Any]
        let labelWidth: CGFloat
        let width: CGFloat

        init(_ lines: [(label: String, value: String?)], widest: [String]) {
            self.lines = lines.map { ($0.label, $0.value ?? "—") }
            let font = lines.count > 1
                ? NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
                : NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
            self.attributes = attributes
            func measure(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: attributes).width) }
            labelWidth = lines.map { measure($0.label) }.max() ?? 0
            width = labelWidth + (widest.map(measure).max() ?? 0)
        }

        func draw(at x: CGFloat, height: CGFloat) {
            guard let font = attributes[.font] as? NSFont else { return }
            // Center the digits themselves, not the font's line box, which has uneven space around them.
            let spacing: CGFloat = 10
            let top = height / 2 + CGFloat(lines.count - 1) * spacing / 2 - font.capHeight / 2
            for (i, line) in lines.enumerated() {
                let y = top - CGFloat(i) * spacing + font.descender
                (line.label as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: attributes)
                let valueWidth = (line.value as NSString).size(withAttributes: attributes).width
                (line.value as NSString).draw(at: NSPoint(x: x + width - valueWidth, y: y), withAttributes: attributes)
            }
        }
    }

    private let columns: [Column]
    /// Read by VoiceOver.
    let text: String

    init(_ s: SystemSample, _ metrics: Set<Metric>) {
        columns = Metric.allCases.filter(metrics.contains).compactMap { metric in
            switch metric {
            case .cpu: return Column([("CPU ", Format.percent(s.cpu))], widest: ["100%"])
            case .gpu: return Column([("GPU ", s.gpu.map(Format.percent))], widest: ["100%"])
            case .memory: return Column([(L("内存 ", "RAM "), Format.percent(s.memory.fraction))], widest: ["100%"])
            case .temperature: return Column([("", s.cpuTemperature.map(Format.celsius))], widest: ["100°C"])
            case .power: return Column([("", s.systemPower.map(Format.watts))], widest: ["8.8 W", "888 W"])
            case .disk: return nil
            case .network:
                return Column([("↑ ", Self.rate(s.netOut)), ("↓ ", Self.rate(s.netIn))],
                              widest: ["KB", "MB", "GB"].flatMap { ["88.8 \($0)/s", "888 \($0)/s"] })
            }
        }
        text = columns.flatMap(\.lines).map { $0.label + $0.value }.joined(separator: "  ")
    }

    /// At most three digits, starting at KB: "0.3 KB/s", "28.1 KB/s", "105 KB/s", "1.0 MB/s".
    static func rate(_ bytes: Double) -> String {
        var v = max(0, bytes) / 1000, unit = 0
        let units = ["KB", "MB", "GB"]
        while v >= 999.5, unit < units.count - 1 { v /= 1000; unit += 1 }
        return String(format: v >= 99.95 ? "%.0f %@/s" : "%.1f %@/s", v, units[unit])
    }

    var image: NSImage {
        let icon = MenuBarIcon.image, columns = columns
        guard !columns.isEmpty else { return icon }
        let gap: CGFloat = 7, height: CGFloat = 22
        let total = icon.size.width + columns.reduce(0) { $0 + gap + $1.width }
        let image = NSImage(size: NSSize(width: total, height: height), flipped: false) { _ in
            icon.draw(in: NSRect(x: 0, y: (height - icon.size.height) / 2, width: icon.size.width, height: icon.size.height))
            var x = icon.size.width
            for column in columns {
                column.draw(at: x + gap, height: height)
                x += gap + column.width
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
