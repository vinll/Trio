import Darwin
import Foundation
import IOKit

struct SystemSample {
    struct Memory {
        var total: UInt64 = 0, app: UInt64 = 0, wired: UInt64 = 0, compressed: UInt64 = 0, cached: UInt64 = 0
        var swapUsed: UInt64 = 0
        /// Kernel pressure level: 1 normal, 2 warning, 4 critical.
        var pressure: Int32 = 1
        var used: UInt64 { app + wired + compressed }
        var fraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
    }
    struct Fan { var rpm: Double, max: Double }

    var cpuUser = 0.0, cpuSystem = 0.0
    var cores: [Double] = []
    var loadAverage: [Double] = []
    var gpu: Double?
    var memory = Memory()
    var cpuTemperature: Double?, gpuTemperature: Double?, ssdTemperature: Double?
    var fans: [Fan] = []
    var systemPower: Double?
    var chipPower = EnergyReport.Watts()
    var diskRead = 0.0, diskWrite = 0.0
    var diskTotal: UInt64 = 0, diskFree: UInt64 = 0
    var netIn = 0.0, netOut = 0.0
    var netInTotal: UInt64 = 0, netOutTotal: UInt64 = 0

    var cpu: Double { cpuUser + cpuSystem }
}

/// Reads whole-machine counters. Used from one serial queue only.
final class SystemSampler {
    private let smc = SMC()
    private lazy var temperatureKeys = smc.map(TemperatureKeys.init)
    private lazy var energy = EnergyReport()
    private var lastTicks: [[UInt32]] = []
    private var lastDisk: (read: UInt64, write: UInt64)?
    private var lastNet: [String: (rx: UInt64, tx: UInt64)] = [:]
    private var lastTime: TimeInterval?
    private var capacity: (total: UInt64, free: UInt64) = (0, 0)
    private var capacityTime = -Double.infinity

    func sample() -> SystemSample {
        var s = SystemSample()
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = lastTime.map { now - $0 }
        lastTime = now

        readCPU(&s)
        readMemory(&s)
        s.gpu = Self.gpuUtilization()
        readSensors(&s)
        readDisk(&s, elapsed)
        readNetwork(&s, elapsed)
        return s
    }

    private func readCPU(_ s: inout SystemSample) {
        var count: natural_t = 0, info: processor_info_array_t?, infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        let states = Int(CPU_STATE_MAX)
        let ticks = (0..<Int(count)).map { core in
            (0..<states).map { UInt32(bitPattern: info[core * states + $0]) }
        }
        defer { lastTicks = ticks }
        guard lastTicks.count == ticks.count else { return }

        var user = 0.0, system = 0.0, all = 0.0
        for (new, old) in zip(ticks, lastTicks) {
            let d = zip(new, old).map { Double($0 &- $1) }
            let total = d.reduce(0, +)
            let u = d[Int(CPU_STATE_USER)] + d[Int(CPU_STATE_NICE)], sys = d[Int(CPU_STATE_SYSTEM)]
            s.cores.append(total > 0 ? (u + sys) / total : 0)
            user += u; system += sys; all += total
        }
        if all > 0 { s.cpuUser = user / all; s.cpuSystem = system / all }
        var load = [Double](repeating: 0, count: 3)
        if getloadavg(&load, 3) == 3 { s.loadAverage = load }
    }

    private func readMemory(_ s: inout SystemSample) {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        s.memory.total = ProcessInfo.processInfo.physicalMemory
        guard status == KERN_SUCCESS else { return }
        // Same breakdown as Activity Monitor.
        let page = UInt64(vm_kernel_page_size)
        let anonymous = UInt64(vm.internal_page_count), purgeable = UInt64(vm.purgeable_count)
        s.memory.app = (anonymous > purgeable ? anonymous - purgeable : 0) * page
        s.memory.wired = UInt64(vm.wire_count) * page
        s.memory.compressed = UInt64(vm.compressor_page_count) * page
        s.memory.cached = (UInt64(vm.external_page_count) + purgeable) * page

        var swap = xsw_usage(), size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 { s.memory.swapUsed = swap.xsu_used }
        var level: Int32 = 1
        size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 { s.memory.pressure = level }
    }

    private func readSensors(_ s: inout SystemSample) {
        if let smc, let keys = temperatureKeys {
            func average(_ names: [String]) -> Double? {
                let values = names.compactMap { smc.value($0) }.filter { $0 > 5 && $0 < 130 }
                return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
            }
            s.cpuTemperature = average(keys.cpu)
            s.gpuTemperature = average(keys.gpu)
            s.ssdTemperature = average(keys.ssd)
            s.fans = (0..<Int(smc.value("FNum") ?? 0)).compactMap { i in
                smc.value("F\(i)Ac").map { .init(rpm: $0, max: smc.value("F\(i)Mx") ?? 0) }
            }
            s.systemPower = smc.value("PSTR").flatMap { $0 > 0 ? $0 : nil }
        }
        if let energy { s.chipPower = energy.sample() }
    }

    // MARK: - IOKit registry

    private static func forEachService(_ className: String, _ body: (io_registry_entry_t) -> Void) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            body(service)
            IOObjectRelease(service)
        }
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func gpuUtilization() -> Double? {
        var best: Double?
        forEachService("IOAccelerator") { service in
            guard let stats = property(service, "PerformanceStatistics") as? [String: Any],
                  let value = (stats["Device Utilization %"] as? NSNumber)?.doubleValue else { return }
            best = max(best ?? 0, value / 100)
        }
        return best
    }

    private func readDisk(_ s: inout SystemSample, _ elapsed: TimeInterval?) {
        var read: UInt64 = 0, write: UInt64 = 0
        Self.forEachService("IOBlockStorageDriver") { service in
            // Mounted disk images live on a real disk; counting them too would double the traffic.
            let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
            let proto = IORegistryEntrySearchCFProperty(service, kIOServicePlane, "Protocol Characteristics" as CFString,
                                                        kCFAllocatorDefault, options) as? [String: Any]
            if proto?["Physical Interconnect"] as? String == "Virtual Interface" { return }
            guard let stats = Self.property(service, "Statistics") as? [String: Any] else { return }
            read += (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            write += (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        if let lastDisk, let elapsed, elapsed > 0, read >= lastDisk.read, write >= lastDisk.write {
            s.diskRead = Double(read - lastDisk.read) / elapsed
            s.diskWrite = Double(write - lastDisk.write) / elapsed
        }
        lastDisk = (read, write)

        // Asking for the free space involves another process; it changes slowly.
        defer { (s.diskTotal, s.diskFree) = capacity }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - capacityTime > 30 else { return }
        capacityTime = now
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        var root = URL(fileURLWithPath: "/")
        root.removeAllCachedResourceValues()
        if let values = try? root.resourceValues(forKeys: keys) {
            capacity = (UInt64(values.volumeTotalCapacity ?? 0), UInt64(max(0, values.volumeAvailableCapacityForImportantUsage ?? 0)))
        }
    }

    /// Interface byte counters kept by the kernel. Reading them opens no connection.
    private func readNetwork(_ s: inout SystemSample, _ elapsed: TimeInterval?) {
        // Per-interface MIB rather than NET_RT_IFLIST2, which cuts the totals to 32 bits.
        func mib(_ tail: [Int32]) -> [Int32] { [CTL_NET, PF_LINK, NETLINK_GENERIC] + tail }
        var count: Int32 = 0, size = MemoryLayout<Int32>.size
        var query = mib([IFMIB_SYSTEM, IFMIB_IFCOUNT])
        guard sysctl(&query, 5, &count, &size, nil, 0) == 0, count > 0 else { return }

        var current: [String: (rx: UInt64, tx: UInt64)] = [:]
        for index in 1...count {
            var data = ifmibdata()
            size = MemoryLayout<ifmibdata>.size
            query = mib([IFMIB_IFDATA, index, IFDATA_GENERAL])
            guard sysctl(&query, 6, &data, &size, nil, 0) == 0 else { continue }
            let name = withUnsafeBytes(of: data.ifmd_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            // Physical interfaces only: a VPN's utun traffic also passes through enX.
            if name.hasPrefix("en") || name.hasPrefix("pdp_ip") {
                current[name] = (data.ifmd_data.ifi_ibytes, data.ifmd_data.ifi_obytes)
            }
        }
        for (name, now) in current {
            s.netInTotal += now.rx
            s.netOutTotal += now.tx
            guard let elapsed, elapsed > 0, let old = lastNet[name], now.rx >= old.rx, now.tx >= old.tx else { continue }
            s.netIn += Double(now.rx - old.rx) / elapsed
            s.netOut += Double(now.tx - old.tx) / elapsed
        }
        lastNet = current
    }
}
