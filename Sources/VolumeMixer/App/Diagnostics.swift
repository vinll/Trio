import AppKit
import SwiftUI

/// Command-line modes for checking a build. They exit without starting the app.
@MainActor
enum Diagnostics {
    /// Diagnostics never change saved settings.
    nonisolated(unsafe) private(set) static var isActive = false

    static func runIfRequested() {
        let args = CommandLine.arguments
        func value(after flag: String) -> String? {
            guard let i = args.firstIndex(of: flag) else { return nil }
            return i + 1 < args.count ? args[i + 1] : ""
        }
        isActive = args.count > 1
        if args.contains("--en") { AppLanguage.isChinese = false }
        if args.contains("--zh") { AppLanguage.isChinese = true }
        if args.contains("--list") { listAudioApps() }
        else if args.contains("--stats") { printStats() }
        else if args.contains("--test-first-drag") { testFirstDrag() }
        else if args.contains("--test-ocr") { testOCR() }
        else if args.contains("--test-output") { testOutput() }
        else if args.contains("--test-output-menu") { testOutputMenu() }
        else if args.contains("--test-menubar") { testMenuBar(picture: value(after: "--picture")) }
        else if args.contains("--test-popup") { testPopup(picturesIn: value(after: "--pictures"), dark: args.contains("--dark")) }
        else if let action = value(after: "--login-item") { loginItem(action) }
        else if let path = value(after: "--snapshot") {
            // --snapshot out.png [--tab monitor|volume|settings] [--expand cpu|…] [--dark] [--all] [--en|--zh]
            snapshot(to: path, tab: value(after: "--tab") ?? "monitor", expand: value(after: "--expand").flatMap(Metric.init),
                     dark: args.contains("--dark"), allApps: args.contains("--all"))
        } else if let unknown = args.dropFirst().first(where: { $0.hasPrefix("--") }) {
            // Never start a second full copy of the app because of a mistyped option.
            print("未知参数: \(unknown)")
            exit(2)
        } else { return }
        exit(0)
    }

    private static func listAudioApps() {
        let device = CA.defaultOutputDevice
        print("输出设备: \(CA.deviceName(device) ?? "?") [\(CA.deviceUID(device) ?? "?")]")
        for object in CA.processObjects {
            let pid = CA.pid(ofProcess: object)
            guard pid > 0 else { continue }
            let id = AppIdentity.resolve(pid: pid)
            print("obj \(object)\tpid \(pid)\t\(id.name)\t(\(id.key)) \(CA.isRunningOutput(object) ? "▶︎ 播放中" : "")")
        }
    }

    private static func loginItem(_ action: String) {
        let settings = AppSettings.shared
        if action == "on" || action == "off" { settings.setLaunchAtLogin(action == "on") } else { settings.refreshLoginItemStatus() }
        print("开机启动: \(settings.launchAtLogin ? "已开启" : "已关闭")\(settings.loginItemNote.map { "（\($0)）" } ?? "")")
    }

    private static func printStats() {
        let system = SystemSampler(), processes = ProcessSampler()
        _ = system.sample(); _ = processes.sample()
        Thread.sleep(forTimeInterval: 2)
        let t0 = CFAbsoluteTimeGetCurrent()
        let s = system.sample()
        let t1 = CFAbsoluteTimeGetCurrent()
        let apps = processes.sample() ?? []
        let t2 = CFAbsoluteTimeGetCurrent()
        print("CPU \(Format.finePercent(s.cpu))  核心 \(s.cores.map(Format.percent))  负载 \(s.loadAverage)")
        print("GPU \(s.gpu.map(Format.percent) ?? "-")")
        print("内存 \(Format.memory(s.memory.used)) / \(Format.memory(s.memory.total))  \(s.memory)")
        print("温度 CPU \(s.cpuTemperature ?? -1)  GPU \(s.gpuTemperature ?? -1)  SSD \(s.ssdTemperature ?? -1)  风扇 \(s.fans)")
        print("功耗 整机 \(s.systemPower ?? -1)  \(s.chipPower)")
        print("硬盘 读 \(Format.rate(s.diskRead)) 写 \(Format.rate(s.diskWrite))  可用 \(Format.storage(s.diskFree)) / \(Format.storage(s.diskTotal))")
        print("网络 ↓\(Format.rate(s.netIn)) ↑\(Format.rate(s.netOut))  累计 \(Format.storage(s.netInTotal)) / \(Format.storage(s.netOutTotal))")
        print("应用 \(apps.count) 个，CPU 合计 \(Format.finePercent(apps.map(\.cpu).reduce(0, +)))")
        for (title, key) in [("CPU", { $0.cpu * 100 }), ("内存MB", { Double($0.memory) / 1_048_576 }),
                             ("功耗W", { $0.power }), ("硬盘B/s", { $0.disk })] as [(String, (AppUsage) -> Double)] {
            let top = apps.sorted { key($0) > key($1) }.prefix(4)
            print("  \(title): " + top.map { "\(AppIdentity.display(path: $0.id).name) \(String(format: "%.2f", key($0)))" }.joined(separator: ", "))
        }
        print(String(format: "采样耗时 系统 %.1f ms  进程 %.1f ms", (t1 - t0) * 1000, (t2 - t1) * 1000))
    }

    /// Presses and drags on an overlay window that is not key, as happens right after the shortcut.
    private static func testFirstDrag() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        guard let screen = NSScreen.main else { return }
        let window = CaptureOverlayWindow(screen: screen)
        window.alphaValue = 0
        let view = CaptureOverlayView(frame: CGRect(origin: .zero, size: screen.frame.size), screen: screen)
        window.contentView = view
        let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        view.configure(screen: screen, screenshot: context.makeImage()!, detectedWindows: [])
        var selected = false
        view.onSelectionLockChanged = { selected = $0 }
        window.orderFrontRegardless()

        func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
            let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            window.sendEvent(event)
        }
        print("浮层是否已是主窗口: \(window.isKeyWindow)")
        send(.leftMouseDown, 200, 200)
        send(.leftMouseDragged, 300, 300)
        send(.leftMouseDragged, 420, 360)
        print("第一次拖动选中区域: \(selected ? "成功" : "失败")")
        window.orderOut(nil)
    }

    /// Recognizes a drawn sample in both scripts, exactly as a screenshot selection would be.
    private static func testOCR() {
        let lines = ["截图文字识别测试", "Hello VolumeMixer 2026"]
        let size = CGSize(width: 900, height: 260)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            for (i, line) in lines.enumerated() {
                (line as NSString).draw(at: CGPoint(x: 40, y: 150 - CGFloat(i) * 90), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 52), .foregroundColor: NSColor.black])
            }
            return true
        }
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        func wait(upTo seconds: Double, until condition: () -> Bool) {
            let limit = CFAbsoluteTimeGetCurrent() + seconds
            while !condition(), CFAbsoluteTimeGetCurrent() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
        let launch = CFAbsoluteTimeGetCurrent()
        OCRService.prepare()
        wait(upTo: 60) { OCRService.isReady }
        print(String(format: "启动时准备模型 %@ %.0f ms", OCRService.isReady ? "✓" : "✗", (CFAbsoluteTimeGetCurrent() - launch) * 1000))
        let start = CFAbsoluteTimeGetCurrent()
        var done = false
        OCRService.recognizeDocument(in: cgImage, selectionLocalRect: CGRect(origin: .zero, size: size)) { result in
            switch result {
            case .success(let doc):
                print("文字识别 \(doc.lines.map(\.text) == lines ? "✓" : "✗ 结果不符"): \(doc.lines.map(\.text))")
            case .failure(let error):
                print("文字识别 ✗ \(error as NSError)")
            }
            done = true
        }
        wait(upTo: 40) { done }
        print(done ? String(format: "用时 %.0f ms", (CFAbsoluteTimeGetCurrent() - start) * 1000) : "文字识别 ✗ 超时")
    }

    /// Lists the output devices and switches to another one and back, unless something is playing.
    private static func testOutput() {
        let current = CA.defaultOutputDevice, devices = CA.outputDevices
        for device in devices { print("\(device.id == current ? "●" : "○") \(device.name)") }
        // Setting the device that is already active is inaudible, and shows that the sandbox allows it.
        do { try CA.setDefaultOutputDevice(current); print("允许设置播放设备 ✓") } catch { print("允许设置播放设备 ✗ \(error)") }
        // Trio itself keeps its volume devices running even while they are silent.
        let playing = CA.processObjects.filter(CA.isRunningOutput).map { AppIdentity.resolve(pid: CA.pid(ofProcess: $0)) }
            .filter { $0.key != Bundle.main.bundleIdentifier }
        guard playing.isEmpty else { return print("正在播放（\(playing.map(\.name).joined(separator: "、"))），跳过实际切换") }
        guard let other = devices.first(where: { $0.id != current }) else { return }
        let mixer = Mixer()
        mixer.tapsEnabled = false
        mixer.start(listenForChanges: false)
        func wait() { RunLoop.main.run(until: Date().addingTimeInterval(0.5)) }
        mixer.selectOutput(other.id); wait()
        print("切换到 \(other.name) \(CA.defaultOutputDevice == other.id && mixer.outputDevice == other.id ? "✓" : "✗ \(mixer.outputError ?? "")")")
        mixer.selectOutput(current); wait()
        print("切换回来 \(CA.defaultOutputDevice == current ? "✓" : "✗ \(mixer.outputError ?? "")")")
    }

    /// Clicks the device name in a freshly opened popup; the menu must stay open after the button is released.
    private static func testOutputMenu() {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        Mixer.shared.tapsEnabled = false
        Mixer.shared.start(listenForChanges: false)
        let controller = StatusItemController()
        nonisolated(unsafe) var opened: CFAbsoluteTime?, closed: CFAbsoluteTime?, menu: NSMenu?
        let center = NotificationCenter.default
        center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            opened = CFAbsoluteTimeGetCurrent(); menu = note.object as? NSMenu
        }
        center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { _ in closed = CFAbsoluteTimeGetCurrent() }

        // NSApp.run() is not running here, so hand out the events ourselves.
        func pump(_ seconds: TimeInterval) {
            let limit = Date().addingTimeInterval(seconds)
            while Date() < limit {
                if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
            }
        }
        func after(_ seconds: TimeInterval, _ action: @escaping () -> Void) {
            RunLoop.main.add(Timer(timeInterval: seconds, repeats: false) { _ in action() }, forMode: .common)
        }
        pump(0.5)
        // In real use another app is in front when the popup opens.
        let front = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.finder" }
        if let front { NSApp.yieldActivation(to: front) }
        front?.activate()
        NSApp.deactivate()
        for _ in 0..<30 where NSApp.isActive { pump(0.1) }
        print("打开弹窗前应用激活 \(NSApp.isActive)")
        controller.togglePopover()
        pump(0.6)
        for attempt in 1...2 {
            guard let view = controller.popoverView, let window = view.window else { return print("弹窗没有打开") }
            // Just inside the device name: below the tabs, at the left edge.
            let x = view.safeAreaInsets.left + 40, y = view.safeAreaInsets.top + 59
            let point = view.convert(NSPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y), to: nil)
            do { print("应用激活 \(NSApp.isActive) 弹窗为主窗口 \(window.isKeyWindow) 点到 \(window.contentView?.superview?.hitTest(point).map { "\(type(of: $0))" } ?? "-")") }
            func send(_ type: NSEvent.EventType) {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: attempt, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else { return }
                NSApp.postEvent(event, atStart: false)
            }
            (opened, closed, menu) = (nil, nil, nil)
            let start = CFAbsoluteTimeGetCurrent()
            after(0.05) { send(.leftMouseDown) }
            after(0.15) { send(.leftMouseUp) }
            after(1.2) { menu?.cancelTracking() }
            pump(1.6)
            func ms(_ t: CFAbsoluteTime?) -> String { t.map { String(format: "%.0f ms", ($0 - start) * 1000) } ?? "-" }
            let stayed = opened != nil && (closed ?? start) - start > 1
            if attempt == 2 {
                controller.togglePopover()
                pump(1)
                print("关闭弹窗后应用激活 \(NSApp.isActive)，前台 \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "-")")
            }
            print("第 \(attempt) 次点击 \(stayed ? "✓ 菜单保持打开" : "✗") 打开 \(ms(opened)) 关闭 \(ms(closed)) 项目 \(menu?.items.map(\.title) ?? [])")
        }
    }

    /// The menu bar readings must keep one width whatever the values are.
    private static func testMenuBar(picture: String?) {
        let rates: [Double] = [0, 9, 950, 5_400, 28_100, 66_400, 99_960, 105_000, 999_400, 999_700, 1_000_000, 12_345_678, 118_000_000, 2_400_000_000]
        for metrics in [Set([Metric.network]), Set(Metric.allCases)] {
            var images: [NSImage] = []
            for (i, rate) in rates.enumerated() {
                var s = SystemSample()
                s.netIn = rate; s.netOut = rates[rates.count - 1 - i]
                let load = Double(i) / Double(rates.count - 1)
                s.cpuUser = load; s.gpu = 1 - load; s.cpuTemperature = 5 + load * 100; s.systemPower = 3 + load * 180
                let readout = MenuBarReadout(s, metrics)
                print("\(Int(readout.image.size.width)) pt  \(readout.text)")
                images.append(readout.image)
            }
            print("菜单栏高 \(NSStatusBar.system.thickness)  图高 \(images[0].size.height)  宽 \(images[0].size.width)")
            print("宽度固定 \(Set(images.map(\.size.width)).count == 1 ? "✓" : "✗")")
            guard let picture else { continue }
            // White on blue at menu bar height, as it appears on a Retina display.
            let bar = NSStatusBar.system.thickness, size = NSSize(width: images[0].size.width + 24, height: CGFloat(images.count) * (bar + 4))
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
            rep.size = size
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor.white.setFill(); NSRect(origin: .zero, size: size).fill()
            for (i, image) in images.enumerated() {
                let row = NSRect(x: 0, y: size.height - CGFloat(i + 1) * (bar + 4) + 4, width: size.width, height: bar)
                NSColor(srgbRed: 0.33, green: 0.47, blue: 0.63, alpha: 1).setFill(); row.fill()
                let white = NSImage(size: image.size, flipped: false) { image.draw(in: $0); NSColor.white.set(); $0.fill(using: .sourceAtop); return true }
                white.draw(at: NSPoint(x: 12, y: row.midY - image.size.height / 2), from: .zero, operation: .sourceOver, fraction: 1)
            }
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(picture)-\(metrics.count).png"))
        }
    }

    /// Opens the real popup and checks that it follows its content when that grows and shrinks.
    private static func testPopup(picturesIn folder: String?, dark: Bool) {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let controller = StatusItemController(), monitor = SystemMonitor.shared, settings = AppSettings.shared
        Mixer.shared.tapsEnabled = false
        Mixer.shared.start(listenForChanges: false)
        monitor.start()
        func wait(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        wait(0.5)
        controller.togglePopover()
        for (tab, expanded) in [(PanelTab.monitor, nil), (.monitor, .memory), (.monitor, nil), (.volume, nil), (.monitor, .cpu)] as [(PanelTab, Metric?)] {
            (settings.tab, monitor.expanded) = (tab, expanded)
            wait(0.5)
            guard let sizes = controller.popoverSizes else { print("弹窗没有打开"); return }
            let ok = abs(sizes.shown.height - sizes.content.height) < 1
            print("\(tab.rawValue) \(expanded?.rawValue ?? "-"): 弹窗 \(Int(sizes.shown.height)) 内容 \(Int(sizes.content.height)) \(ok ? "✓" : "✗ 不一致")")
            if let folder, let window = controller.popoverWindow {
                let backdrop = makeBackdrop(behind: window)
                defer { backdrop.close() }
                wait(0.5)
                save(window, over: backdrop, to: "\(folder)/popup-\(tab.rawValue)-\(expanded?.rawValue ?? "list")\(dark ? "-dark" : "").png")
            }
        }
        controller.togglePopover()
        wait(0.2)
        print("关闭后已释放: \(controller.popoverSizes == nil)")
    }

    /// The popup over a colorful backdrop, glass included. Only our own two windows are read.
    private static func save(_ window: NSWindow, over backdrop: NSWindow, to path: String) {
        typealias Capture = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return }
        var ids = [window, backdrop].map { UnsafeRawPointer(bitPattern: UInt($0.windowNumber)) }
        guard let list = CFArrayCreate(nil, &ids, ids.count, nil),
              let image = unsafeBitCast(symbol, to: Capture.self)(.null, list, 0)?.takeRetainedValue()
        else { return print("无法截取弹窗") }
        do { try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)) }
        catch { print("写入失败: \(error.localizedDescription)") }
    }

    /// Bright, black and warm areas: the hardest cases for text on glass.
    private static func makeBackdrop(behind window: NSWindow) -> NSWindow {
        let size = CGSize(width: window.frame.width + 40, height: 720)
        let backdrop = NSWindow(contentRect: CGRect(x: window.frame.minX - 20, y: window.frame.maxY - size.height, width: size.width, height: size.height),
                                styleMask: .borderless, backing: .buffered, defer: false)
        let picture = NSImage(size: size, flipped: false) { rect in
            NSGradient(colors: [.brown, .orange])?.draw(in: rect, angle: 30)
            NSColor.white.setFill(); CGRect(x: 0, y: rect.height - 130, width: rect.width, height: 130).fill()
            NSColor.black.setFill(); CGRect(x: 0, y: rect.height - 200, width: rect.width, height: 70).fill()
            NSColor.systemTeal.setFill(); CGRect(x: 0, y: 0, width: rect.width / 2, height: rect.height - 330).fill()
            return true
        }
        backdrop.contentView = NSImageView(image: picture)
        backdrop.level = NSWindow.Level(window.level.rawValue - 1)
        backdrop.isReleasedWhenClosed = false
        backdrop.orderFrontRegardless()
        return backdrop
    }

    private static func snapshot(to path: String, tab: String, expand: Metric?, dark: Bool, allApps: Bool) {
        _ = NSApplication.shared
        let mixer = Mixer()
        mixer.tapsEnabled = false
        mixer.start(listenForChanges: false)
        mixer.showAllApps = allApps
        let monitor = SystemMonitor.shared, settings = AppSettings.shared
        settings.tab = PanelTab(rawValue: tab) ?? .monitor
        monitor.expanded = expand
        settings.refreshLoginItemStatus()

        let root: AnyView = tab == "settings"
            ? AnyView(SettingsView(mixer: mixer, settings: settings, snap: .shared, recorder: HotkeyRecorder(), folder: SaveFolderModel()))
            : AnyView(PanelView(settings: settings, snap: .shared, mixer: mixer, monitor: monitor, openSettings: {}))
        let host = NSHostingView(rootView: root.background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 900),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        if tab == "monitor" {
            monitor.wantsApps = true
            monitor.start()
        }
        RunLoop.main.run(until: Date().addingTimeInterval(tab == "monitor" ? 9 : 0.6))
        window.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        print("fitting: \(host.fittingSize)")
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        do {
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        } catch { print("写入失败: \(error.localizedDescription)") }
    }
}
