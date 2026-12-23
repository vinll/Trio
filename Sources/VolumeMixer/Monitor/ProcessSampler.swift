import Darwin
import Foundation

/// Resource use of one app, helpers included.
struct AppUsage: Identifiable {
    /// Path of the app bundle, or of the executable for command-line programs.
    let id: String
    /// Share of the whole machine, 0...1.
    var cpu = 0.0
    var memory: UInt64 = 0
    /// Disk traffic in bytes per second.
    var disk = 0.0
    /// CPU energy, in watts.
    var power = 0.0
}

/// Per-app usage for every process this user may inspect. Processes owned by the system
/// are off limits without administrator rights, so they are not part of the result.
final class ProcessSampler {
    private struct Snapshot { var start: UInt64, cpu: UInt64, disk: UInt64, energy: UInt64 }

    private var last: [pid_t: Snapshot] = [:]
    private var owners: [pid_t: (start: UInt64, path: String)] = [:]
    private var lastTime: TimeInterval?
    private let coreCount = Double(ProcessInfo.processInfo.activeProcessorCount)
    private let secondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1e9
    }()

    /// Forget the previous reading, so the next interval doesn't span the time we were idle.
    func reset() {
        last = [:]
        lastTime = nil
    }

    /// nil until there are two readings to compare.
    func sample() -> [AppUsage]? {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = lastTime.map { now - $0 }
        lastTime = now

        var current: [pid_t: Snapshot] = [:]
        var apps: [String: AppUsage] = [:]
        for pid in Self.allPids() {
            var usage = rusage_info_v6()
            let status = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            }
            guard status == 0 else { continue }
            let snapshot = Snapshot(start: usage.ri_proc_start_abstime,
                                    cpu: usage.ri_user_time + usage.ri_system_time,
                                    disk: usage.ri_diskio_bytesread + usage.ri_diskio_byteswritten,
                                    energy: usage.ri_energy_nj)
            current[pid] = snapshot

            if owners[pid]?.start != snapshot.start {
                guard let path = AppIdentity.ownerPath(pid: pid) else { continue }
                owners[pid] = (snapshot.start, path)
            }
            guard let path = owners[pid]?.path else { continue }

            var app = apps[path] ?? AppUsage(id: path)
            app.memory += usage.ri_phys_footprint
            if let old = last[pid], old.start == snapshot.start, let elapsed, elapsed > 0 {
                func delta(_ a: UInt64, _ b: UInt64) -> Double { a > b ? Double(a - b) : 0 }
                app.cpu += delta(snapshot.cpu, old.cpu) * secondsPerTick / elapsed / coreCount
                app.disk += delta(snapshot.disk, old.disk) / elapsed
                app.power += delta(snapshot.energy, old.energy) / 1e9 / elapsed
            }
            apps[path] = app
        }
        owners = owners.filter { current[$0.key] != nil }
        last = current
        return elapsed == nil ? nil : Array(apps.values)
    }

    private static func allPids() -> [pid_t] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        let stride = MemoryLayout<kinfo_proc>.stride
        size += 64 * stride // processes may start in between
        var list = [kinfo_proc](repeating: kinfo_proc(), count: size / stride)
        guard sysctl(&mib, 4, &list, &size, nil, 0) == 0 else { return [] }
        return list.prefix(size / stride).map(\.kp_proc.p_pid).filter { $0 > 0 }
    }
}
