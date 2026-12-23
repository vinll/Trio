import SwiftUI

enum Format {
    static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
    static func finePercent(_ v: Double) -> String { String(format: "%.1f%%", v * 100) }
    static func celsius(_ v: Double) -> String { "\(Int(v.rounded()))°C" }
    static func watts(_ v: Double) -> String { String(format: v < 10 ? "%.1f W" : "%.0f W", v) }
    static func memory(_ v: UInt64) -> String { scaled(Double(v), base: 1024) }
    static func storage(_ v: UInt64) -> String { scaled(Double(v), base: 1000) }
    static func rate(_ v: Double) -> String { scaled(v, base: 1000) + "/s" }

    private static func scaled(_ value: Double, base: Double) -> String {
        var v = value, unit = 0
        let units = ["B", "KB", "MB", "GB", "TB"]
        while v >= base, unit < units.count - 1 { v /= base; unit += 1 }
        return String(format: unit == 0 || v >= 100 ? "%.0f %@" : "%.1f %@", v, units[unit])
    }
}

struct MonitorView: View {
    @ObservedObject var monitor: SystemMonitor

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Metric.allCases) { metric in
                MetricRow(metric: metric, monitor: monitor)
                if monitor.expanded == metric {
                    MetricDetail(metric: metric, monitor: monitor)
                        .padding(EdgeInsets(top: 2, leading: Style.inset, bottom: 12, trailing: Style.inset))
                }
            }
        }
    }
}

extension Metric {
    var title: String {
        switch self {
        case .cpu: return L("处理器", "CPU")
        case .gpu: return L("图形", "GPU")
        case .memory: return L("内存", "Memory")
        case .temperature: return L("温度", "Temperature")
        case .power: return L("能耗", "Power")
        case .disk: return L("硬盘", "Disk")
        case .network: return L("网络", "Network")
        }
    }
    var symbol: String {
        switch self {
        case .cpu: return "cpu"
        case .gpu: return "square.3.layers.3d"
        case .memory: return "memorychip"
        case .temperature: return "thermometer.medium"
        case .power: return "bolt"
        case .disk: return "internaldrive"
        case .network: return "network"
        }
    }

    func range(_ series: [[Double]]) -> ClosedRange<Double> {
        switch self {
        case .cpu, .gpu, .memory: return 0...1
        case .temperature: return 20...110
        case .power: return 0...Self.roundedUp(series.joined().max() ?? 0, floor: 20)
        case .disk, .network: return 0...Self.roundedUp(series.joined().max() ?? 0, floor: 100_000)
        }
    }

    /// Next 1 / 2 / 5 × 10ⁿ, so the scale doesn't jitter with every sample.
    private static func roundedUp(_ value: Double, floor: Double) -> Double {
        guard value > floor else { return floor }
        let magnitude = pow(10, Foundation.floor(log10(value)))
        return ([1, 2, 5, 10].first { $0 * magnitude >= value } ?? 10) * magnitude
    }
}

private struct MetricRow: View {
    let metric: Metric
    @ObservedObject var monitor: SystemMonitor

    var body: some View {
        let series = monitor.history.series(metric)
        let warning = self.warning
        Button {
            monitor.expanded = monitor.expanded == metric ? nil : metric
        } label: {
            HStack(spacing: 8) {
                Image(systemName: metric.symbol)
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                Text(metric.title).lineLimit(1).fixedSize()
                if let warning {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .help(warning)
                }
                Spacer(minLength: 4)
                Sparkline(series: series, range: metric.range(series))
                    .frame(minWidth: 40, maxWidth: 84)
                    .frame(height: 20)
                value
                    .frame(width: 96, alignment: .trailing)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(monitor.expanded == metric ? 90 : 0))
            }
            .padding(.horizontal, Style.inset)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .rowHighlight()
        .accessibilityLabel(metric.title)
    }

    @ViewBuilder private var value: some View {
        let s = monitor.sample
        switch metric {
        case .cpu: single(Format.percent(s.cpu))
        case .gpu: single(s.gpu.map(Format.percent) ?? "—")
        case .memory: single(Format.memory(s.memory.used))
        case .temperature: single(s.cpuTemperature.map(Format.celsius) ?? "—")
        case .power: single(s.systemPower.map(Format.watts) ?? "—")
        case .disk: pair(L("读 ", "R ") + Format.rate(s.diskRead), L("写 ", "W ") + Format.rate(s.diskWrite))
        case .network: pair("↓ " + Format.rate(s.netIn), "↑ " + Format.rate(s.netOut))
        }
    }

    private func single(_ text: String) -> some View {
        Text(text).font(.body.monospacedDigit()).lineLimit(1)
    }

    private func pair(_ a: String, _ b: String) -> some View {
        VStack(alignment: .trailing, spacing: 1) { Text(a); Text(b) }
            .font(.caption.monospacedDigit())
            .lineLimit(1)
    }

    private var warning: String? {
        let s = monitor.sample
        switch metric {
        case .memory where s.memory.pressure >= 2: return s.memory.pressure >= 4
            ? L("内存压力严重", "Memory pressure is critical") : L("内存压力偏高", "Memory pressure is high")
        case .temperature where (s.cpuTemperature ?? 0) >= 95: return L("处理器温度偏高", "The processor is running hot")
        case .disk where s.diskTotal > 0 && Double(s.diskFree) / Double(s.diskTotal) < 0.05: return L("硬盘空间不足 5%", "Less than 5% disk space left")
        default: return nil
        }
    }
}

private struct MetricDetail: View {
    let metric: Metric
    @ObservedObject var monitor: SystemMonitor

    var body: some View {
        let s = monitor.sample
        VStack(alignment: .leading, spacing: 10) {
            chart
            switch metric {
            case .cpu:
                CoreBars(cores: s.cores)
                facts([(L("用户", "User"), Format.percent(s.cpuUser)), (L("系统", "System"), Format.percent(s.cpuSystem)),
                       (L("闲置", "Idle"), Format.percent(max(0, 1 - s.cpu))),
                       (L("平均负载", "Load average"), s.loadAverage.map { String(format: "%.1f", $0) }.joined(separator: " / "))])
                TopApps(monitor: monitor, title: L("占用处理器最多", "Most CPU"), value: \.cpu, format: Format.finePercent)
            case .gpu:
                facts([(L("GPU 温度", "Temperature"), s.gpuTemperature.map(Format.celsius) ?? "—"),
                       (L("GPU 功耗", "Power"), s.chipPower.gpu.map(Format.watts) ?? "—")])
            case .memory:
                facts([(L("已使用", "Used"), "\(Format.memory(s.memory.used)) / \(Format.memory(s.memory.total))"),
                       (L("内存压力", "Pressure"), s.memory.pressure >= 4 ? L("严重", "Critical") : s.memory.pressure >= 2 ? L("偏高", "High") : L("正常", "Normal")),
                       (L("App 内存", "App memory"), Format.memory(s.memory.app)), (L("联动内存", "Wired"), Format.memory(s.memory.wired)),
                       (L("被压缩", "Compressed"), Format.memory(s.memory.compressed)), (L("已缓存文件", "Cached files"), Format.memory(s.memory.cached)),
                       (L("已使用的交换", "Swap used"), Format.memory(s.memory.swapUsed))])
                TopApps(monitor: monitor, title: L("占用内存最多", "Most memory"), value: { Double($0.memory) }, format: { Format.memory(UInt64($0)) })
            case .temperature:
                facts([(L("处理器", "CPU"), s.cpuTemperature.map(Format.celsius) ?? "—"),
                       (L("图形", "GPU"), s.gpuTemperature.map(Format.celsius) ?? "—"),
                       (L("固态硬盘", "SSD"), s.ssdTemperature.map(Format.celsius) ?? "—")]
                      + s.fans.enumerated().map { i, fan in (L("风扇 \(i + 1)", "Fan \(i + 1)"), L("\(Int(fan.rpm)) 转/分", "\(Int(fan.rpm)) rpm")) })
            case .power:
                facts([(L("整机", "Whole Mac"), s.systemPower.map(Format.watts) ?? "—"),
                       (L("图形", "GPU"), s.chipPower.gpu.map(Format.watts) ?? "—")]
                      + [(L("处理器", "CPU"), s.chipPower.cpu), (L("神经引擎", "Neural Engine"), s.chipPower.ane)].compactMap { name, watts in
                          watts.map { (name, Format.watts($0)) }
                      })
                TopApps(monitor: monitor, title: L("处理器耗电最多", "Most CPU power"), value: \.power, format: { String(format: "%.2f W", $0) })
            case .disk:
                CapacityBar(used: s.diskTotal > s.diskFree ? s.diskTotal - s.diskFree : 0, total: s.diskTotal)
                TopApps(monitor: monitor, title: L("读写硬盘最多", "Most disk activity"), value: \.disk, format: Format.rate)
            case .network:
                facts([(L("开机以来接收", "Received"), Format.storage(s.netInTotal)), (L("开机以来发送", "Sent"), Format.storage(s.netOutTotal))])
            }
        }
    }

    @ViewBuilder private var chart: some View {
        let series = monitor.history.series(metric)
        let labels: [String] = switch metric {
        case .disk: [L("读", "Read"), L("写", "Write")]
        case .network: [L("下载", "Down"), L("上传", "Up")]
        default: [metric.title]
        }
        let format: (Double) -> String = switch metric {
        case .cpu, .gpu, .memory: Format.percent
        case .temperature: Format.celsius
        case .power: Format.watts
        case .disk, .network: Format.rate
        }
        HistoryChart(series: series, labels: labels, range: metric.range(series), format: format)
    }

    private func facts(_ items: [(String, String)]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 18), GridItem(.flexible())], spacing: 4) {
            ForEach(items, id: \.0) { item in
                HStack {
                    Text(item.0).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Text(item.1).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                }
            }
        }
        .font(.caption)
    }
}

private struct CoreBars: View {
    let cores: [Double]

    var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(cores.enumerated()), id: \.offset) { i, load in
                GeometryReader { proxy in
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 2).fill(.quaternary.opacity(0.6))
                        RoundedRectangle(cornerRadius: 2).fill(ChartColor.first)
                            .frame(height: max(1, proxy.size.height * load))
                    }
                }
                .help(L("核心 \(i + 1)：\(Format.percent(load))", "Core \(i + 1): \(Format.percent(load))"))
            }
        }
        .frame(height: 28)
    }
}

private struct CapacityBar: View {
    let used: UInt64
    let total: UInt64

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3).fill(.quaternary.opacity(0.6))
                    RoundedRectangle(cornerRadius: 3).fill(ChartColor.first)
                        .frame(width: total > 0 ? proxy.size.width * CGFloat(Double(used) / Double(total)) : 0)
                }
            }
            .frame(height: 8)
            HStack {
                Text(L("已用 \(Format.storage(used))", "\(Format.storage(used)) used"))
                Spacer()
                Text(L("可用 \(Format.storage(total - min(used, total))) / 共 \(Format.storage(total))", "\(Format.storage(total - min(used, total))) free of \(Format.storage(total))"))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}

private struct TopApps: View {
    @ObservedObject var monitor: SystemMonitor
    let title: String
    let value: (AppUsage) -> Double
    let format: (Double) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            let top = monitor.topApps(by: value)
            // Always five lines, so the popup doesn't jump while values come and go.
            ForEach(0..<5, id: \.self) { i in
                HStack(spacing: 6) {
                    if top.indices.contains(i) {
                        let info = monitor.display(top[i])
                        Image(nsImage: info.icon).resizable().frame(width: 16, height: 16)
                        Text(info.name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(format(value(top[i]))).monospacedDigit()
                    } else {
                        Text(i == 0 ? (monitor.hasAppUsage ? L("暂无", "None") : L("正在统计…", "Measuring…")) : " ").foregroundStyle(.tertiary)
                        Spacer()
                    }
                }
                .font(.caption)
                .frame(height: 16)
            }
        }
    }
}
