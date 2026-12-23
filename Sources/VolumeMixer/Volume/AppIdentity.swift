import AppKit
import Darwin

/// Which user-facing application an audio-producing process belongs to.
/// Helper processes (browser renderers, WebKit GPU process, XPC services…) are
/// folded into the app that is "responsible" for them.
struct AppIdentity {
    let key: String
    let name: String
    let icon: NSImage

    private typealias ResponsiblePidFn = @convention(c) (pid_t) -> pid_t
    private static let responsiblePid: ResponsiblePidFn? = {
        // RTLD_DEFAULT == (void *)-2 on Darwin
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        else { return nil }
        return unsafeBitCast(sym, to: ResponsiblePidFn.self)
    }()

    static func resolve(pid: pid_t) -> AppIdentity {
        var target = pid
        if let fn = responsiblePid {
            let r = fn(pid)
            if r > 0 { target = r }
        }

        if let path = executablePath(target) ?? executablePath(pid) {
            if let appURL = appBundle(pid: target, executable: path) {
                let bundle = Bundle(url: appURL)
                let key = bundle?.bundleIdentifier ?? appURL.path
                let running = NSRunningApplication(processIdentifier: target)
                let name = (running?.bundleURL == appURL ? running?.localizedName : nil)
                    ?? (bundle?.localizedInfoDictionary?["CFBundleDisplayName"] as? String)
                    ?? (bundle?.infoDictionary?["CFBundleDisplayName"] as? String)
                    ?? (bundle?.infoDictionary?["CFBundleName"] as? String)
                    ?? appURL.deletingPathExtension().lastPathComponent
                return AppIdentity(key: key, name: name, icon: NSWorkspace.shared.icon(forFile: appURL.path))
            }
            let exe = URL(fileURLWithPath: path)
            return AppIdentity(key: path, name: exe.lastPathComponent,
                               icon: NSWorkspace.shared.icon(forFile: path))
        }

        return AppIdentity(key: "pid:\(pid)", name: L("进程 \(pid)", "Process \(pid)"),
                           icon: NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage())
    }

    /// Path of the app bundle responsible for `pid`, or of the executable when there is none.
    static func ownerPath(pid: pid_t) -> String? {
        var target = pid
        if let responsible = responsiblePid?(pid), responsible > 0 { target = responsible }
        guard let path = executablePath(target) ?? executablePath(pid) else { return nil }
        return appBundle(pid: target, executable: path)?.path ?? path
    }

    static func display(path: String) -> (name: String, icon: NSImage) {
        var name = FileManager.default.displayName(atPath: path)
        if name.hasSuffix(".app") { name.removeLast(4) }
        return (name, NSWorkspace.shared.icon(forFile: path))
    }

    private static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let len = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard len > 0 else { return nil }
        return String(cString: buffer)
    }

    /// Some apps (Chrome) run from a temporary clone whose path has no ".app" folder in it;
    /// then ask the system which app the process was launched as.
    private static func appBundle(pid: pid_t, executable: String) -> URL? {
        outermostAppBundle(in: executable)
            ?? NSRunningApplication(processIdentifier: pid)?.bundleURL.flatMap { outermostAppBundle(in: $0.path) }
    }

    private static func outermostAppBundle(in path: String) -> URL? {
        var url = URL(fileURLWithPath: "/")
        for component in URL(fileURLWithPath: path).pathComponents.dropFirst() {
            url.appendPathComponent(component)
            if component.hasSuffix(".app") { return url }
        }
        return nil
    }
}
