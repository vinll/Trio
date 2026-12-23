import Foundation
import IOKit

/// Read-only access to the Mac's sensor controller (temperatures, fans, total power).
final class SMC {
    // Mirrors the kernel's SMCKeyData_t (80 bytes).
    private struct Version { var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0; var release: UInt16 = 0 }
    private struct Limits { var version: UInt16 = 0, length: UInt16 = 0; var cpu: UInt32 = 0, gpu: UInt32 = 0, mem: UInt32 = 0 }
    private struct KeyInfo { var size: UInt32 = 0, type: UInt32 = 0; var attributes: UInt8 = 0, pad0: UInt8 = 0, pad1: UInt8 = 0, pad2: UInt8 = 0 }
    private struct Param {
        var key: UInt32 = 0
        var version = Version()
        var limits = Limits()
        var info = KeyInfo()
        var result: UInt8 = 0, status: UInt8 = 0, command: UInt8 = 0
        var index: UInt32 = 0
        var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
    }

    private var connection: io_connect_t = 0
    private var infoCache: [UInt32: KeyInfo] = [:]

    init?() {
        guard MemoryLayout<Param>.stride == 80 else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
    }

    deinit { if connection != 0 { IOServiceClose(connection) } }

    private func call(_ input: Param) -> Param? {
        var input = input, output = Param()
        var size = MemoryLayout<Param>.stride
        let status = IOConnectCallStructMethod(connection, 2, &input, size, &output, &size)
        return status == KERN_SUCCESS && output.result == 0 ? output : nil
    }

    private static func code(_ key: String) -> UInt32 { key.utf8.reduce(0) { $0 << 8 | UInt32($1) } }
    private static func name(_ code: UInt32) -> String {
        String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }, as: UTF8.self)
    }

    private func bytes(_ key: UInt32) -> (type: UInt32, data: [UInt8])? {
        let info: KeyInfo
        if let cached = infoCache[key] {
            info = cached
        } else {
            var request = Param()
            request.key = key
            request.command = 9 // key info
            guard let reply = call(request) else { return nil }
            info = reply.info
            infoCache[key] = info
        }
        var request = Param()
        request.key = key
        request.info.size = info.size
        request.command = 5 // read
        guard let reply = call(request) else { return nil }
        return (info.type, withUnsafeBytes(of: reply.bytes) { Array($0.prefix(Int(info.size))) })
    }

    func value(_ key: String) -> Double? {
        guard let (type, data) = bytes(Self.code(key)) else { return nil }
        switch type {
        case Self.code("flt ") where data.count >= 4:
            let v = Double(data.withUnsafeBytes { $0.loadUnaligned(as: Float.self) })
            return v.isFinite ? v : nil
        case Self.code("ui8 ") where !data.isEmpty:
            return Double(data[0])
        default:
            return nil
        }
    }

    func allKeys(prefix: String) -> [String] {
        guard let count = bytes(Self.code("#KEY"))?.data.reduce(0, { $0 << 8 | Int($1) }) else { return [] }
        return (0..<count).compactMap { index in
            var request = Param()
            request.command = 8 // key at index
            request.index = UInt32(index)
            guard let reply = call(request) else { return nil }
            let name = Self.name(reply.key)
            return name.hasPrefix(prefix) ? name : nil
        }
    }
}

/// Which SMC keys make up "CPU / GPU / SSD temperature" on this chip.
struct TemperatureKeys {
    var cpu: [String]
    var gpu: [String]
    var ssd: [String]

    init(smc: SMC) {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var buffer = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0)
        let brand = String(cString: buffer)

        if brand.contains("M1") {
            cpu = ["Tp09", "Tp0T", "Tp01", "Tp05", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0X", "Tp0b"]
            gpu = ["Tg05", "Tg0D", "Tg0L", "Tg0T"]
        } else if brand.contains("M2") {
            cpu = ["Tp1h", "Tp1t", "Tp1p", "Tp1l", "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0X", "Tp0b", "Tp0f", "Tp0j"]
            gpu = ["Tg0f", "Tg0j"]
        } else {
            cpu = []
            gpu = []
        }
        // Unknown chip: average every plausible core sensor instead.
        func readable(_ keys: [String]) -> [String] { keys.filter { (smc.value($0) ?? 0) > 5 } }
        cpu = readable(cpu)
        gpu = readable(gpu)
        if cpu.isEmpty { cpu = readable(smc.allKeys(prefix: "Tp")) }
        if gpu.isEmpty { gpu = readable(smc.allKeys(prefix: "Tg")) }
        ssd = readable(["TH0x", "TH0a", "TH0b"])
    }
}
