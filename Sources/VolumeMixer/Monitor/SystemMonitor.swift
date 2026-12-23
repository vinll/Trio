import AppKit
import Combine

enum Metric: String, CaseIterable, Identifiable {
    case cpu, gpu, memory, temperature, power, disk, network
    var id: String { rawValue }
}

struct History {
    static let capacity = 60 // two minutes at one sample every two seconds
    private(set) var values: [Metric: [[Double]]] = [:]

    func series(_ metric: Metric) -> [[Double]] { values[metric] ?? [] }

    mutating func append(_ metric: Metric, _ points: [Double?]) {
        guard points.allSatisfy({ $0 != nil }) else { return }
        var series = values[metric] ?? points.map { _ in [] }
        for (i, point) in points.enumerated() {
            series[i].append(point!)
            if series[i].count > Self.capacity { series[i].removeFirst() }
        }
        values[metric] = series
    }
}

@MainActor
final class SystemMonitor: ObservableObject {
    static let shared = SystemMonitor()
    nonisolated static let interval: TimeInterval = 2

    @Published private(set) var sample = SystemSample()
    @Published private(set) var history = History()
    @Published private(set) var apps: [AppUsage] = []
    @Published private(set) var hasAppUsage = false
    @Published var expanded: Metric? = UserDefaults.standard.string(forKey: "monitor.expanded").flatMap(Metric.init) {
        didSet { if !Diagnostics.isActive { UserDefaults.standard.set(expanded?.rawValue, forKey: "monitor.expanded") } }
    }

    /// Touched only on `queue`.
    private struct Samplers: @unchecked Sendable { let system = SystemSampler(), processes = ProcessSampler() }
    private let queue = DispatchQueue(label: "app.volumemixer.monitor", qos: .utility)
    private lazy var samplers = Samplers()
    private var timer: Timer?
    private var isSampling = false
    private var names: [String: (name: String, icon: NSImage)] = [:]

    /// Per-app usage is only collected while someone is looking at it.
    var wantsApps = false {
        didSet {
            guard wantsApps != oldValue else { return }
            if wantsApps {
                let samplers = samplers
                queue.async { samplers.processes.reset() }
                tick()
            } else {
                hasAppUsage = false
                apps = []
            }
        }
    }

    func start() {
        guard timer == nil else { return }
        tick()
        let timer = Timer(timeInterval: Self.interval, repeats: true) { _ in
            Task { @MainActor in SystemMonitor.shared.tick() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard !isSampling else { return }
        isSampling = true
        let samplers = samplers, wantsApps = wantsApps
        queue.async {
            let sample = samplers.system.sample()
            let apps = wantsApps ? samplers.processes.sample() : nil
            DispatchQueue.main.async { self.publish(sample, apps) }
        }
    }

    private var isFirstSample = true

    private func publish(_ new: SystemSample, _ apps: [AppUsage]?) {
        isSampling = false
        sample = new
        if wantsApps, let apps {
            self.apps = apps
            hasAppUsage = true
        }
        // Rates need two readings; the first one would draw a false zero.
        if isFirstSample { isFirstSample = false; return }
        var h = history
        h.append(.cpu, [new.cpu])
        h.append(.gpu, [new.gpu])
        h.append(.memory, [new.memory.fraction])
        h.append(.temperature, [new.cpuTemperature])
        h.append(.power, [new.systemPower])
        h.append(.disk, [new.diskRead, new.diskWrite])
        h.append(.network, [new.netIn, new.netOut])
        history = h
    }

    func topApps(by value: (AppUsage) -> Double, count: Int = 5) -> [AppUsage] {
        Array(apps.sorted { value($0) > value($1) }.prefix(count).filter { value($0) > 0 })
    }

    func display(_ app: AppUsage) -> (name: String, icon: NSImage) {
        if let cached = names[app.id] { return cached }
        let result = AppIdentity.display(path: app.id)
        names[app.id] = result
        return result
    }
}
