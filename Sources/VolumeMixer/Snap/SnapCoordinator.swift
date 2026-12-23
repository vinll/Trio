import AppKit

/// Owns the screenshot feature inside the app: hotkey, capture sessions and pinned images.
@MainActor
final class SnapCoordinator: ObservableObject {
    static let shared = SnapCoordinator()

    @Published private(set) var hotkeyText = HotkeyManager.shared.currentConfig.displayString
    @Published private(set) var hotkeyNote: String?
    @Published private(set) var pinCount = 0

    /// Called right before a capture that was started from our own UI.
    var willCapture: (() -> Void)?

    nonisolated private static let standaloneBundleID = "com.vin.wesnap"
    private var activeSession: CaptureSession?
    private var pinnedWindows: [PinnedImageWindow] = [] { didSet { pinCount = pinnedWindows.count } }
    private var isCapturing = false
    private var antiNapActivity: NSObjectProtocol?

    private init() {}

    func start() {
        // Prevent App Nap so the global hotkey and capture stay instant after hours of idle.
        antiNapActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Instant global screenshot response"
        )
        HotkeyManager.shared.onTrigger = { [weak self] in
            Task { @MainActor in self?.startCapture() }
        }
        registerHotkey()
        OverlayWindowPool.shared.warmUpForCurrentScreens()
        ScreenCaptureService.shared.startKeepWarm()
        OCRService.prepare()

        // The standalone WeSnap uses the same shortcut; take it over only once that app is gone.
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didLaunchApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == Self.standaloneBundleID else { return }
                Task { @MainActor in self?.registerHotkey() }
            }
        }
    }

    // MARK: - Hotkey

    func registerHotkey() {
        let standalone = NSRunningApplication.runningApplications(withBundleIdentifier: Self.standaloneBundleID)
        if standalone.contains(where: { !$0.isTerminated }) {
            HotkeyManager.shared.unregister()
            hotkeyNote = L("独立版 WeSnap 正在运行，退出它之后快捷键会自动由本应用接管", "The standalone WeSnap is running. Quit it and this app takes over the shortcut.")
        } else if HotkeyManager.shared.register() {
            hotkeyNote = nil
        } else {
            hotkeyNote = L("快捷键被占用，请在设置里换一个", "The shortcut is in use by another app. Choose another one in Settings.")
        }
        hotkeyText = HotkeyManager.shared.currentConfig.displayString
    }

    func changeHotkey(to config: HotkeyConfig) -> Bool {
        let ok = HotkeyManager.shared.register(config: config)
        registerHotkey()
        return ok
    }

    // MARK: - Capture

    /// From a button or menu: let our own popup disappear first so it isn't in the picture.
    func captureFromUI(after delay: TimeInterval = 0.25) {
        willCapture?()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.startCapture() }
    }

    static let delays = [3, 5, 10]
    private var countdown: Task<Void, Never>?

    func startDelayedCapture(seconds: Int) {
        willCapture?()
        countdown?.cancel()
        countdown = Task { [weak self] in
            for left in stride(from: seconds, to: 0, by: -1) {
                // Short enough that the last one has faded out before the picture is taken.
                ToastHUD.show(L("\(left) 秒后截屏", "Capturing in \(left)"), iconName: "timer", duration: 0.6)
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            self?.startCapture()
        }
    }

    /// Texts that were already built in the old language.
    func languageDidChange() {
        registerHotkey()
        if activeSession == nil { OverlayWindowPool.shared.rebuild() }
    }

    func startCapture() {
        guard activeSession == nil, !isCapturing else { return }
        let tTrigger = CFAbsoluteTimeGetCurrent()
        isCapturing = true
        Task {
            defer { isCapturing = false }
            do {
                let results = try await ScreenCaptureService.shared.captureAllDisplays()
                presentOverlay(with: results, tTrigger: tTrigger, tCaptured: CFAbsoluteTimeGetCurrent())
            } catch CaptureError.permissionDenied {
                ScreenCaptureService.shared.requestPermissionIfNeeded()
                showPermissionAlert()
            } catch {
                ToastHUD.show(error.localizedDescription, iconName: "xmark.circle.fill", duration: 2.0)
            }
        }
    }

    private func presentOverlay(with captures: [DisplayCaptureResult], tTrigger: CFAbsoluteTime, tCaptured: CFAbsoluteTime) {
        let session = CaptureSession(captures: captures)
        let tInit = CFAbsoluteTimeGetCurrent()
        session.onFinish = { [weak self] in self?.activeSession = nil }
        session.onPinImage = { [weak self] image, rect in self?.pin(image, at: rect) }
        activeSession = session
        session.start()
        let tShown = CFAbsoluteTimeGetCurrent()

        // Measured on the next run loop turn, after CATransaction::commit has finished.
        DispatchQueue.main.async {
            let tDone = CFAbsoluteTimeGetCurrent()
            ScreenCaptureService.shared.logPerf(String(
                format: "present capture=%.1fms init=%.1fms show=%.1fms commit=%.1fms totalReady=%.1fms",
                (tCaptured - tTrigger) * 1000, (tInit - tCaptured) * 1000, (tShown - tInit) * 1000,
                (tDone - tShown) * 1000, (tDone - tTrigger) * 1000
            ))
        }
    }

    // MARK: - Pinned images

    private func pin(_ image: NSImage, at rect: CGRect) {
        let pin = PinnedImageWindow(image: image, screenRect: rect)
        pin.onClosed = { [weak self] closed in self?.pinnedWindows.removeAll { $0 === closed } }
        pinnedWindows.append(pin)
        pin.makeKeyAndOrderFront(nil)
        ToastHUD.show(L("已钉在屏幕上（滚轮缩放 · 双击关闭）", "Pinned (scroll to zoom · double-click to close)"), iconName: "pin.fill", duration: 1.5)
    }

    func closeAllPins() {
        let pins = pinnedWindows
        pinnedWindows.removeAll()
        for pin in pins {
            pin.orderOut(nil)
            pin.close()
        }
    }

    // MARK: - Folder & permission

    func openSaveFolder() {
        SaveSettings.withDirectoryAccess { _ = NSWorkspace.shared.open($0) }
    }

    func checkPermission() {
        if ScreenCaptureService.shared.hasScreenCapturePermission() {
            ToastHUD.show(L("录屏权限已开启，可正常使用", "Screen Recording is allowed"), iconName: "checkmark.shield.fill")
        } else {
            ScreenCaptureService.shared.requestPermissionIfNeeded()
            showPermissionAlert()
        }
    }

    private func showPermissionAlert() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L("需要开启“录屏与系统录音”权限", "Allow Screen Recording")
        alert.informativeText = L(
            "请在“系统设置 → 隐私与安全性 → 录屏与系统录音”上方的列表中打开本应用，然后重启它。\n\n如果已经打开却仍然看到这个提示，请先点“-”移除旧条目，再重新添加。",
            "Turn this app on in System Settings → Privacy & Security → Screen & System Audio Recording, then restart it.\n\nIf it is already on and you still see this, remove the entry with “-” and add it again.")
        alert.alertStyle = .informational
        alert.addButton(withTitle: L("打开系统设置", "Open System Settings"))
        alert.addButton(withTitle: L("立即重启本应用", "Restart App"))
        alert.addButton(withTitle: L("稍后", "Later"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        case .alertSecondButtonReturn:
            relaunch()
        default:
            break
        }
    }

    private func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, error in
            guard error == nil else { return }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}
