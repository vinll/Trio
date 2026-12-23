import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Mixer.shared.start()
        SystemMonitor.shared.start()
        SnapCoordinator.shared.start()
        statusItem = StatusItemController()
    }

    func applicationWillTerminate(_ notification: Notification) {
        Mixer.shared.shutdown()
    }
}

MainActor.assumeIsolated { Diagnostics.runIfRequested() }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
