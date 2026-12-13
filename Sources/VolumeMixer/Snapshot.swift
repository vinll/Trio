import AppKit
import SwiftUI

enum Snapshot {
    static func render(to path: String, showAll: Bool) {
        _ = NSApplication.shared
        let mixer = Mixer()
        mixer.tapsEnabled = false
        mixer.start(listenForChanges: false)
        mixer.showAllApps = showAll

        let host = NSHostingView(rootView: MixerView(mixer: mixer))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 900),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        // Let SwiftUI lay out, measure the list, and the fitter resize the window.
        for _ in 0..<5 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)); host.layoutSubtreeIfNeeded() }

        print("rows: \(mixer.visibleEntries.count)  fitting: \(host.fittingSize)  window: \(window.frame.size)")
        let bounds = host.bounds
        guard let rep = host.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        host.cacheDisplay(in: bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
