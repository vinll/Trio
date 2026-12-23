import Carbon
import Foundation

final class HotkeyManager {
    static let shared = HotkeyManager()

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private let storageKey = "WeSnap.GlobalHotkeyConfig"

    var onTrigger: (() -> Void)?

    private(set) var currentConfig: HotkeyConfig

    private init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(HotkeyConfig.self, from: data) {
            self.currentConfig = decoded
        } else {
            self.currentConfig = .defaultConfig
        }
        installEventHandler()
    }

    deinit {
        unregister()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
        }
    }

    private func installEventHandler() {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData -> OSStatus in
                guard let userData = userData else { return noErr }
                let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async {
                    manager.onTrigger?()
                }
                return noErr
            },
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
    }

    /// Registers `config` (or the current shortcut). A new shortcut is stored only once the
    /// system accepted it; otherwise the previous one stays active.
    @discardableResult
    func register(config: HotkeyConfig? = nil) -> Bool {
        let previous = currentConfig
        unregister()
        let wanted = config ?? previous

        let hotKeyID = EventHotKeyID(signature: OSType(0x57534E50), id: 1) // 'WSNP'
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            wanted.keyCode,
            wanted.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr else {
            if config != nil { register() }
            return false
        }
        hotKeyRef = ref
        currentConfig = wanted
        if config != nil, let encoded = try? JSONEncoder().encode(wanted) {
            UserDefaults.standard.set(encoded, forKey: storageKey)
        }
        return true
    }

    func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }
}
