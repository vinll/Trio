import CoreAudio
import Foundation

struct CoreAudioError: Error, CustomStringConvertible {
    let status: OSStatus
    let operation: String

    var description: String {
        let code = UInt32(bitPattern: status)
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) {
            return "\(operation) \(L("失败", "failed")) ('\(String(decoding: bytes, as: UTF8.self))')"
        }
        return "\(operation) \(L("失败", "failed")) (\(status))"
    }
}

@inline(__always)
func check(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else { throw CoreAudioError(status: status, operation: operation) }
}

struct OutputDevice: Identifiable, Equatable {
    let id: AudioObjectID
    let name: String
}

enum CA {
    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func value<T>(_ object: AudioObjectID,
                         _ selector: AudioObjectPropertySelector,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                         default defaultValue: T) -> T {
        var addr = address(selector, scope: scope)
        var size = UInt32(MemoryLayout<T>.size)
        var result = defaultValue
        let status = withUnsafeMutablePointer(to: &result) {
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0)
        }
        return status == noErr ? result : defaultValue
    }

    static func array<T>(_ object: AudioObjectID,
                         _ selector: AudioObjectPropertySelector,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                         of _: T.Type) -> [T] {
        var addr = address(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        let result = [T](unsafeUninitializedCapacity: count) { buffer, initialized in
            let status = AudioObjectGetPropertyData(object, &addr, 0, nil, &size, buffer.baseAddress!)
            initialized = status == noErr ? Int(size) / MemoryLayout<T>.stride : 0
        }
        return result
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var ref: Unmanaged<CFString>?
        let status = AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &ref)
        guard status == noErr, let ref else { return nil }
        return ref.takeRetainedValue() as String
    }

    // MARK: - System

    static var defaultOutputDevice: AudioObjectID {
        value(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice,
              default: AudioObjectID(kAudioObjectUnknown))
    }

    static func deviceUID(_ device: AudioObjectID) -> String? {
        string(device, kAudioDevicePropertyDeviceUID)
    }

    static func deviceName(_ device: AudioObjectID) -> String? {
        string(device, kAudioObjectPropertyName)
    }

    static func streamCount(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        array(device, kAudioDevicePropertyStreams, scope: scope, of: AudioStreamID.self).count
    }

    static func setDefaultOutputDevice(_ device: AudioObjectID) throws {
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice), device = device
        try check(AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
                                             UInt32(MemoryLayout<AudioObjectID>.size), &device),
                  L("切换播放设备", "Switching the output device"))
    }

    /// Everything the user can pick as the sound output, as in System Settings.
    static var outputDevices: [OutputDevice] {
        let ids = array(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices, of: AudioObjectID.self).filter {
            streamCount($0, scope: kAudioObjectPropertyScopeOutput) > 0
                && value($0, kAudioDevicePropertyIsHidden, default: UInt32(0)) == 0
                && value($0, kAudioDevicePropertyDeviceCanBeDefaultDevice, scope: kAudioObjectPropertyScopeOutput, default: UInt32(0)) != 0
                // Our own per-app volume devices are private, but this process still sees them.
                && deviceUID($0)?.hasPrefix(ProcessTap.uidPrefix) != true
        }
        let named = ids.map { ($0, deviceName($0) ?? L("未知设备", "Unknown device")) }
        return named.map { id, name in
            // Two monitors of the same model have the same name; tell them apart by their connection.
            let isDuplicate = named.filter { $0.1 == name }.count > 1
            return OutputDevice(id: id, name: isDuplicate ? transport(id).map { "\(name) (\($0))" } ?? name : name)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func transport(_ device: AudioObjectID) -> String? {
        switch value(device, kAudioDevicePropertyTransportType, default: UInt32(0)) {
        case kAudioDeviceTransportTypeBuiltIn: return L("内置", "Built-in")
        case kAudioDeviceTransportTypeUSB: return "USB"
        case kAudioDeviceTransportTypeHDMI: return "HDMI"
        case kAudioDeviceTransportTypeDisplayPort: return "DisplayPort"
        case kAudioDeviceTransportTypeThunderbolt: return "Thunderbolt"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "Bluetooth"
        case kAudioDeviceTransportTypeAirPlay: return "AirPlay"
        default: return nil
        }
    }

    // MARK: - Processes (macOS 14.2+)

    static var processObjects: [AudioObjectID] {
        array(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList, of: AudioObjectID.self)
    }

    static func pid(ofProcess object: AudioObjectID) -> pid_t {
        value(object, kAudioProcessPropertyPID, default: pid_t(-1))
    }

    static func isRunningOutput(_ object: AudioObjectID) -> Bool {
        value(object, kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) != 0
    }

    // MARK: - Listeners

    @discardableResult
    static func listen(_ object: AudioObjectID,
                       _ selector: AudioObjectPropertySelector,
                       queue: DispatchQueue = .main,
                       _ handler: @escaping () -> Void) -> Bool {
        var addr = address(selector)
        return AudioObjectAddPropertyListenerBlock(object, &addr, queue) { _, _ in handler() } == noErr
    }
}
