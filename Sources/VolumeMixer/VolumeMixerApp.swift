import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Mixer.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        Mixer.shared.shutdown()
    }
}

@main
struct VolumeMixerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        // `VolumeMixer --list`: print the audio apps that were detected, then exit.
        if CommandLine.arguments.contains("--list") {
            let device = CA.defaultOutputDevice
            print("输出设备: \(CA.deviceName(device) ?? "?") [\(CA.deviceUID(device) ?? "?")]")
            for object in CA.processObjects {
                let pid = CA.pid(ofProcess: object)
                guard pid > 0 else { continue }
                let id = AppIdentity.resolve(pid: pid)
                let playing = CA.isRunningOutput(object) ? "▶︎ 播放中" : ""
                print("obj \(object)\tpid \(pid)\t\(id.name)\t(\(id.key)) \(playing)")
            }
            exit(0)
        }
        // `VolumeMixer --login-item on|off|status`: manage launch at login from the command line.
        if let i = CommandLine.arguments.firstIndex(of: "--login-item") {
            let arg = i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1] : "status"
            let mixer = Mixer()
            if arg == "on" || arg == "off" { mixer.setLaunchAtLogin(arg == "on") } else { mixer.refreshLoginItemStatus() }
            print("开机启动: \(mixer.launchAtLogin ? "已开启" : "已关闭")\(mixer.loginItemNote.map { "（\($0)）" } ?? "")")
            exit(0)
        }
        // `VolumeMixer --snapshot out.png [--all]`: render the popup to an image (no taps created).
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            Snapshot.render(to: CommandLine.arguments[i + 1], showAll: CommandLine.arguments.contains("--all"))
            exit(0)
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MixerView(mixer: Mixer.shared)
        } label: {
            Image(systemName: "slider.horizontal.3")
        }
        .menuBarExtraStyle(.window)
        .windowResizability(.contentSize)
    }
}
