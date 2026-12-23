import AppKit
import SwiftUI

/// Records a new global shortcut. The old one is switched off meanwhile, so pressing it is possible.
@MainActor
final class HotkeyRecorder: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var hint: String?
    private var keyMonitor: Any?

    func toggle() { isRecording ? cancel() : start() }

    private func start() {
        isRecording = true
        hint = L("按下 ⌘ / ⌃ / ⌥ 加一个键，按 Esc 取消", "Press ⌘, ⌃ or ⌥ plus a key. Esc cancels.")
        HotkeyManager.shared.unregister()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isRecording else { return event }
            self.handle(event)
            return nil
        }
    }

    private func handle(_ event: NSEvent) {
        if event.keyCode == 53 { return cancel() }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard !flags.isDisjoint(with: [.command, .control, .option]) else {
            hint = L("请至少包含 ⌘、⌃ 或 ⌥", "Include at least ⌘, ⌃ or ⌥")
            return
        }
        stop()
        apply(HotkeyConfig(keyCode: UInt32(event.keyCode), modifiers: HotkeyConfig.carbonModifiers(from: flags)))
    }

    func reset() {
        stop()
        apply(.defaultConfig)
    }

    private func apply(_ config: HotkeyConfig) {
        hint = SnapCoordinator.shared.changeHotkey(to: config)
            ? L("已设为 \(config.displayString)", "Set to \(config.displayString)") : L("\(config.displayString) 已被占用，请换一个", "\(config.displayString) is already in use. Choose another one.")
    }

    func cancel() {
        guard isRecording else { return }
        stop()
        hint = nil
        SnapCoordinator.shared.registerHotkey()
    }

    private func stop() {
        isRecording = false
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}

@MainActor
final class SaveFolderModel: ObservableObject {
    @Published private(set) var path = SaveSettings.displayPath
    @Published var sound = SoundSettings.current {
        didSet {
            SoundSettings.current = sound
            SoundSettings.preview(sound)
        }
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = L("设为默认路径", "Use This Folder")
        panel.directoryURL = SaveSettings.defaultDirectoryURL
        if panel.runModal() == .OK, let url = panel.url {
            SaveSettings.defaultDirectoryURL = url
            path = SaveSettings.displayPath
        }
    }
}

struct SettingsView: View {
    @ObservedObject var mixer: Mixer
    @ObservedObject var settings: AppSettings
    @ObservedObject var snap: SnapCoordinator
    @ObservedObject var recorder: HotkeyRecorder
    @ObservedObject var folder: SaveFolderModel

    private static let menuBarChoices: [Metric] = [.cpu, .gpu, .memory, .temperature, .power, .network]

    var body: some View {
        Form {
            Section(L("通用", "General")) {
                Picker(L("语言", "Language"), selection: $settings.language) {
                    ForEach(AppLanguage.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle(L("开机自动启动", "Open at login"), isOn: Binding(get: { settings.launchAtLogin }, set: { settings.setLaunchAtLogin($0) }))
                if let note = settings.loginItemNote { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            Section(L("应用音量", "Volume")) {
                Toggle(L("显示所有音频应用，包括没在播放的", "Show all audio apps, even when silent"), isOn: $mixer.showAllApps)
            }
            Section(L("在菜单栏图标旁显示", "Show next to the menu bar icon")) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), spacing: 8) {
                    ForEach(Self.menuBarChoices) { metric in
                        Toggle(metric.title, isOn: Binding(
                            get: { settings.menuBarMetrics.contains(metric) },
                            set: { if $0 { settings.menuBarMetrics.insert(metric) } else { settings.menuBarMetrics.remove(metric) } }
                        ))
                        .toggleStyle(.checkbox)
                    }
                }
            }
            Section(L("WeSnap 截图", "WeSnap Screenshots")) {
                LabeledContent(L("全局快捷键", "Shortcut")) {
                    Button(recorder.isRecording ? L("请按下快捷键…", "Type shortcut…") : snap.hotkeyText) { recorder.toggle() }
                    Button(L("恢复默认", "Reset")) { recorder.reset() }
                }
                if let hint = recorder.hint ?? snap.hotkeyNote { Text(hint).font(.caption).foregroundStyle(.secondary) }
                Picker(L("完成提示音", "Sound"), selection: $folder.sound) {
                    ForEach(SoundOption.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                LabeledContent(L("保存到", "Save to")) {
                    Text(folder.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Button(L("更改…", "Change…")) { folder.choose() }
                    Button(L("打开", "Open")) { snap.openSaveFolder() }
                }
                Text(L(
                    "截图时：单击选中窗口 · 滚轮或 Tab 切换重叠窗口 · 拖动框选 · ⌘S 直接保存 · Esc 取消",
                    "While capturing: click a window · scroll or Tab for windows behind it · drag an area · ⌘S saves · Esc cancels"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let recorder = HotkeyRecorder()

    func show() {
        AppSettings.shared.refreshLoginItemStatus()
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(
                mixer: .shared, settings: .shared, snap: .shared, recorder: recorder, folder: SaveFolderModel()))
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
            updateTitle()
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func updateTitle() { window?.title = L("设置", "Settings") }

    func windowWillClose(_ notification: Notification) {
        recorder.cancel()
        window = nil
    }
}
