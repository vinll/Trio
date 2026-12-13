import AppKit
import Combine
import CoreAudio
import ServiceManagement

final class AppEntry: ObservableObject, Identifiable {
    let id: String
    let name: String
    let icon: NSImage

    @Published var volume: Float = 1
    @Published var muted = false
    @Published var isPlaying = false
    @Published var errorText: String?

    var objectIDs: Set<AudioObjectID> = []
    let gain = GainControl()
    var tap: ProcessTap?
    var failedSignature: String?

    var isCustomized: Bool { muted || abs(volume - 1) > 0.001 }

    init(identity: AppIdentity) {
        id = identity.key
        name = identity.name
        icon = identity.icon
    }
}

final class Mixer: ObservableObject {
    static let shared = Mixer()
    static let maxVolume: Float = 1.5

    @Published private(set) var visibleEntries: [AppEntry] = []
    @Published private(set) var outputDeviceName = ""
    @Published private(set) var launchAtLogin = false
    @Published private(set) var loginItemNote: String?
    /// Measured height of the app list (UI layout only).
    @Published var listHeight: CGFloat = 0
    @Published var showAllApps = UserDefaults.standard.bool(forKey: "showAllApps") {
        didSet {
            UserDefaults.standard.set(showAllApps, forKey: "showAllApps")
            publish()
        }
    }

    private var entries: [String: AppEntry] = [:]
    private var identityCache: [pid_t: AppIdentity] = [:]
    private var outputDevice = AudioObjectID(kAudioObjectUnknown)
    private var outputUID: String?
    private var timer: Timer?
    private let ownPid = ProcessInfo.processInfo.processIdentifier
    /// Diagnostics only: list apps without touching anyone's audio.
    var tapsEnabled = true

    private var savedVolumes: [String: Float] {
        get { (UserDefaults.standard.dictionary(forKey: "volumes") as? [String: Float]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "volumes") }
    }
    private var savedMutes: [String: Bool] {
        get { (UserDefaults.standard.dictionary(forKey: "mutes") as? [String: Bool]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "mutes") }
    }

    func start(listenForChanges: Bool = true) {
        let system = AudioObjectID(kAudioObjectSystemObject)
        CA.listen(system, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in self?.refreshOutputDevice() }
        CA.listen(system, kAudioHardwarePropertyProcessObjectList) { [weak self] in self?.refresh() }
        refreshOutputDevice()
        refreshLoginItemStatus()
        refresh()
        // Playing state per process isn't worth a listener per object; poll it.
        guard listenForChanges else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func shutdown() {
        timer?.invalidate()
        for entry in entries.values {
            entry.tap?.stop()
            entry.tap = nil
        }
    }

    // MARK: - Launch at login

    func refreshLoginItemStatus() {
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled || status == .requiresApproval
        loginItemNote = status == .requiresApproval ? "需要在“系统设置 → 通用 → 登录项”中允许" : nil
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("VolumeMixer: login item change failed: \(error)")
            loginItemNote = "设置失败：\(error.localizedDescription)"
            launchAtLogin = SMAppService.mainApp.status == .enabled
            return
        }
        refreshLoginItemStatus()
    }

    // MARK: - User actions

    func setVolume(_ entry: AppEntry, _ volume: Float) {
        entry.volume = max(0, min(Self.maxVolume, volume))
        savedVolumes[entry.id] = entry.volume
        apply(entry)
    }

    func toggleMute(_ entry: AppEntry) {
        entry.muted.toggle()
        savedMutes[entry.id] = entry.muted
        apply(entry)
    }

    func resetAll() {
        savedVolumes = [:]
        savedMutes = [:]
        for entry in entries.values {
            entry.volume = 1
            entry.muted = false
            entry.gain.value = 1
            entry.tap?.stop()
            entry.tap = nil
            entry.errorText = nil
            entry.failedSignature = nil
        }
        publish()
    }

    // MARK: - State sync

    private func refreshOutputDevice() {
        outputDevice = CA.defaultOutputDevice
        outputUID = CA.deviceUID(outputDevice)
        outputDeviceName = CA.deviceName(outputDevice) ?? "未知设备"
        for entry in entries.values { syncTap(entry) }
    }

    private func refresh() {
        var groups: [String: (identity: AppIdentity, objects: Set<AudioObjectID>, playing: Bool)] = [:]
        var livePids = Set<pid_t>()

        for object in CA.processObjects {
            let pid = CA.pid(ofProcess: object)
            guard pid > 0, pid != ownPid else { continue }
            livePids.insert(pid)
            let identity = identityCache[pid] ?? AppIdentity.resolve(pid: pid)
            identityCache[pid] = identity
            if identity.key == Bundle.main.bundleIdentifier { continue }

            var group = groups[identity.key] ?? (identity, [], false)
            group.objects.insert(object)
            group.playing = group.playing || CA.isRunningOutput(object)
            groups[identity.key] = group
        }
        identityCache = identityCache.filter { livePids.contains($0.key) }

        // Apps that went away.
        for key in entries.keys where groups[key] == nil {
            entries[key]?.tap?.stop()
            entries[key] = nil
        }

        let volumes = savedVolumes, mutes = savedMutes
        for (key, group) in groups {
            let entry: AppEntry
            if let existing = entries[key] {
                entry = existing
            } else {
                entry = AppEntry(identity: group.identity)
                entry.volume = volumes[key] ?? 1
                entry.muted = mutes[key] ?? false
                entry.gain.value = entry.muted ? 0 : entry.volume
                entries[key] = entry
            }
            if entry.isPlaying != group.playing { entry.isPlaying = group.playing }
            entry.objectIDs = group.objects
            syncTap(entry)
        }
        publish()
    }

    private func apply(_ entry: AppEntry) {
        entry.gain.value = entry.muted ? 0 : entry.volume
        syncTap(entry)
        publish()
    }

    /// Creates / rebuilds / keeps the tap for an app. Once an app has been tapped we keep
    /// the tap (even back at 100 %) so moving the slider never causes a dropout.
    private func syncTap(_ entry: AppEntry) {
        guard tapsEnabled, entry.isCustomized || entry.tap != nil,
              let uid = outputUID, !entry.objectIDs.isEmpty else { return }
        if let tap = entry.tap, tap.deviceUID == uid, tap.objectIDs == entry.objectIDs { return }

        let signature = "\(uid)|\(entry.objectIDs.sorted())"
        if entry.failedSignature == signature { return }

        entry.tap?.stop()
        entry.tap = nil
        do {
            entry.tap = try ProcessTap(objectIDs: entry.objectIDs, outputDevice: outputDevice, deviceUID: uid,
                                       gain: entry.gain, label: entry.name)
            entry.errorText = nil
            entry.failedSignature = nil
        } catch {
            entry.errorText = "\(error)"
            entry.failedSignature = signature
            NSLog("VolumeMixer: tap for \(entry.name) failed: \(error)")
        }
    }

    private func publish() {
        let list = entries.values
            .filter { showAllApps || $0.isPlaying || $0.isCustomized || $0.tap != nil }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if list.map(\.id) != visibleEntries.map(\.id) {
            visibleEntries = list
        }
    }
}
