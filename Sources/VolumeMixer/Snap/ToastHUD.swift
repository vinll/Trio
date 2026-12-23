import AppKit

final class ToastHUD {
    private static var currentWindow: NSWindow?
    private static var dismissWorkItem: DispatchWorkItem?

    static func show(_ message: String, iconName: String = "checkmark.circle.fill", duration: TimeInterval = 1.4) {
        DispatchQueue.main.async {
            dismissWorkItem?.cancel()
            currentWindow?.orderOut(nil)

            let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens[0]

            let container = NSVisualEffectView()
            container.material = .hudWindow
            container.blendingMode = .behindWindow
            container.state = .active
            container.wantsLayer = true
            container.layer?.cornerRadius = 12
            container.layer?.masksToBounds = true
            container.layer?.borderWidth = 0.5
            container.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor

            let stack = NSStackView()
            stack.orientation = .horizontal
            stack.spacing = 8
            stack.alignment = .centerY
            stack.translatesAutoresizingMaskIntoConstraints = false

            if let img = NSImage(systemSymbolName: iconName, accessibilityDescription: nil) {
                let iv = NSImageView(image: img)
                iv.contentTintColor = WeChatPalette.green
                iv.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
                stack.addArrangedSubview(iv)
            }

            let label = NSTextField(labelWithString: message)
            label.font = NSFont.systemFont(ofSize: 14, weight: .medium)
            label.textColor = .white
            stack.addArrangedSubview(label)

            container.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 18),
                stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -18),
                stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 11),
                stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -11)
            ])

            let fitting = container.fittingSize
            let width = max(140, fitting.width)
            let height = max(42, fitting.height)
            let frame = NSRect(
                x: screen.frame.midX - width / 2,
                y: screen.frame.minY + screen.frame.height * 0.14,
                width: width,
                height: height
            )

            let window = NSWindow(
                contentRect: frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isOpaque = false
            window.backgroundColor = .clear
            window.level = .statusBar + 10
            window.ignoresMouseEvents = true
            window.hasShadow = true
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.contentView = container
            window.alphaValue = 0
            window.orderFrontRegardless()

            currentWindow = window

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                window.animator().alphaValue = 1.0
            }

            let work = DispatchWorkItem { [weak window] in
                guard let window = window else { return }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.25
                    window.animator().alphaValue = 0
                }, completionHandler: {
                    window.orderOut(nil)
                })
            }
            dismissWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        }
    }
}
