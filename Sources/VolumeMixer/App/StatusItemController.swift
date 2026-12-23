import AppKit
import Combine
import SwiftUI

/// Menu bar icon: click for the popup, right-click for the quick menu.
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let settings = AppSettings.shared
    private let snap = SnapCoordinator.shared
    private let monitor = SystemMonitor.shared
    private let settingsWindow = SettingsWindowController()
    private var shownText: String?
    /// Gets the focus back when the popup closes.
    private var previousApp: NSRunningApplication?
    private var subscriptions = Set<AnyCancellable>()

    override init() {
        super.init()
        if let button = item.button {
            button.image = MenuBarIcon.image
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(clicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        popover.hasFullSizeContent = true
        // The system's own menu bar panels have no arrow. There is no public switch for that.
        if popover.responds(to: Selector(("setShouldHideAnchor:"))) { popover.setValue(true, forKey: "shouldHideAnchor") }
        snap.willCapture = { [weak self] in self?.popover.performClose(nil) }

        settings.languageDidChange = { [weak self] in
            guard let self else { return }
            self.snap.languageDidChange()
            self.settings.refreshLoginItemStatus()
            self.settingsWindow.updateTitle()
            self.updateTitle(self.monitor.sample, self.settings.menuBarMetrics)
        }
        monitor.$sample.combineLatest(settings.$menuBarMetrics)
            .sink { [weak self] sample, metrics in self?.updateTitle(sample, metrics) }
            .store(in: &subscriptions)
        settings.$tab
            .sink { [weak self] tab in
                guard let self else { return }
                self.monitor.wantsApps = self.popover.isShown && tab == .monitor
            }
            .store(in: &subscriptions)
    }

    private func updateTitle(_ sample: SystemSample, _ metrics: Set<Metric>) {
        let readout = MenuBarReadout(sample, metrics)
        guard readout.text != shownText else { return }
        shownText = readout.text
        item.button?.image = readout.image
        item.button?.setAccessibilityLabel(("Trio " + readout.text).trimmingCharacters(in: .whitespaces))
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else {
            togglePopover()
        }
    }

    func togglePopover() {
        if popover.isShown { popover.performClose(nil) } else { showPopover() }
    }

    /// For the self-test: the popup's actual size and the size its content asks for.
    var popoverSizes: (shown: CGSize, content: CGSize)? {
        guard popover.isShown, let view = popover.contentViewController?.view else { return nil }
        return (view.frame.size, view.fittingSize)
    }

    var popoverView: NSView? { popover.contentViewController?.view }
    var popoverWindow: NSWindow? { popoverView?.window }

    private func showPopover() {
        guard let button = item.button else { return }
        settings.tab = .volume
        // Take the focus now. Otherwise the first click in the popup does it, and that focus
        // change closes a menu the same click has just opened.
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front == .current ? nil : front
        NSApp.activate(ignoringOtherApps: true)
        // Built on demand: a closed popup costs nothing.
        let host = NSHostingController(rootView: PanelView(
            settings: settings, snap: snap, mixer: .shared, monitor: monitor,
            openSettings: { [weak self] in self?.openSettings() }))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        // Otherwise it takes the menu bar's look, which depends on the wallpaper.
        popover.appearance = NSApp.effectiveAppearance
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        monitor.wantsApps = settings.tab == .monitor
    }

    func popoverDidClose(_ notification: Notification) {
        monitor.wantsApps = false
        popover.contentViewController = nil
        returnFocus()
    }

    private func returnFocus() {
        guard let previous = previousApp else { return }
        previousApp = nil
        // A click elsewhere may be activating another app, and Settings or a capture may be opening; those win.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, NSApp.isActive, !self.popover.isShown, !previous.isTerminated,
                  NSApp.keyWindow == nil || NSApp.keyWindow is PinnedImageWindow else { return }
            NSApp.yieldActivation(to: previous)
            previous.activate()
        }
    }

    // MARK: - Quick menu

    private func showMenu() {
        popover.performClose(nil)
        let menu = NSMenu()
        menu.delegate = self
        func add(_ title: String, _ action: Selector) {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        add(L("截屏", "Capture") + "  (\(snap.hotkeyText))", #selector(capture))
        let delayed = NSMenu()
        for seconds in SnapCoordinator.delays {
            let choice = delayed.addItem(withTitle: L("\(seconds) 秒后", "In \(seconds) seconds"), action: #selector(captureDelayed), keyEquivalent: "")
            choice.target = self
            choice.tag = seconds
        }
        menu.addItem(withTitle: L("延时截屏", "Capture After Delay"), action: nil, keyEquivalent: "").submenu = delayed
        menu.addItem(.separator())
        add(L("打开截图文件夹", "Open Screenshots Folder"), #selector(openFolder))
        if snap.pinCount > 0 { add(L("关闭全部屏幕贴图", "Close All Pinned Images"), #selector(closePins)) }
        add(L("检查录屏权限…", "Check Screen Recording Permission…"), #selector(checkPermission))
        menu.addItem(.separator())
        add(L("设置…", "Settings…"), #selector(openSettings))
        add(L("退出", "Quit"), #selector(quit))
        // Attaching the menu only for this click keeps the left click for the popup.
        item.menu = menu
        item.button?.performClick(nil)
    }

    func menuDidClose(_ menu: NSMenu) {
        DispatchQueue.main.async { self.item.menu = nil }
    }

    @objc private func capture() { snap.captureFromUI() }
    @objc private func captureDelayed(_ sender: NSMenuItem) { snap.startDelayedCapture(seconds: sender.tag) }
    @objc private func openFolder() { snap.openSaveFolder() }
    @objc private func closePins() { snap.closeAllPins() }
    @objc private func checkPermission() { snap.checkPermission() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func openSettings() {
        popover.performClose(nil)
        settingsWindow.show()
    }
}
