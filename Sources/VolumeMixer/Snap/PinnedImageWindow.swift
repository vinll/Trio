import AppKit

/// WeChat-style "钉在屏幕上" always-on-top zoomable floating screenshot window
final class PinnedImageWindow: NSPanel {
    private let pinnedImage: NSImage
    private let originalSize: CGSize
    private var zoomScale: CGFloat = 1.0
    private let imageView = NSImageView()

    var onClosed: ((PinnedImageWindow) -> Void)?

    override var canBecomeKey: Bool { true }

    init(image: NSImage, screenRect: CGRect) {
        self.pinnedImage = image
        self.originalSize = screenRect.size

        super.init(
            contentRect: screenRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.level = .floating
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.isMovableByWindowBackground = true
        self.isReleasedWhenClosed = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let content = PinnedContentView(frame: CGRect(origin: .zero, size: screenRect.size))
        content.autoresizingMask = [.width, .height]
        content.wantsLayer = true
        content.layer?.cornerRadius = 4
        content.layer?.masksToBounds = true
        content.layer?.borderWidth = 1.5
        content.layer?.borderColor = WeChatPalette.green.withAlphaComponent(0.75).cgColor

        imageView.frame = content.bounds
        imageView.autoresizingMask = [.width, .height]
        imageView.image = image
        imageView.imageScaling = .scaleAxesIndependently
        content.addSubview(imageView)

        content.onDoubleClick = { [weak self] in self?.closePin() }
        content.onScrollZoom = { [weak self] delta in self?.adjustZoom(by: delta) }
        content.onRightClickMenu = { [weak self] event in self?.showContextMenu(with: event) }

        self.contentView = content
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            closePin()
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command), let ch = event.charactersIgnoringModifiers?.lowercased() {
            if ch == "c" {
                copyPinnedImage()
                return
            }
            if ch == "s" {
                savePinnedImage()
                return
            }
            if ch == "w" {
                closePin()
                return
            }
        }
        super.keyDown(with: event)
    }

    private func adjustZoom(by delta: CGFloat) {
        let factor: CGFloat = delta > 0 ? 1.06 : 0.94
        let nextScale = min(4.0, max(0.25, zoomScale * factor))
        guard abs(nextScale - zoomScale) > 0.001 else { return }
        zoomScale = nextScale

        let center = CGPoint(x: frame.midX, y: frame.midY)
        let newW = max(48, round(originalSize.width * zoomScale))
        let newH = max(48, round(originalSize.height * zoomScale))
        let newFrame = CGRect(x: round(center.x - newW / 2), y: round(center.y - newH / 2), width: newW, height: newH)
        setFrame(newFrame, display: true)
    }

    private func showContextMenu(with event: NSEvent) {
        let menu = NSMenu()
        menu.addItem(withTitle: L("复制图片 (⌘C)", "Copy image (⌘C)"), action: #selector(copyPinnedImage), keyEquivalent: "").target = self
        menu.addItem(withTitle: L("保存图片 (⌘S)", "Save image (⌘S)"), action: #selector(savePinnedImage), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L("恢复原始大小 (100%)", "Actual size (100%)"), action: #selector(resetSize), keyEquivalent: "").target = self

        let opacityItem = NSMenuItem(title: L("不透明度", "Opacity"), action: nil, keyEquivalent: "")
        let opacitySub = NSMenu()
        for (title, val) in [("100%", 1.0), ("80%", 0.8), ("60%", 0.6), ("40%", 0.4)] {
            let item = NSMenuItem(title: title, action: #selector(setOpacity(_:)), keyEquivalent: "")
            item.representedObject = val
            item.target = self
            item.state = abs(alphaValue - CGFloat(val)) < 0.05 ? .on : .off
            opacitySub.addItem(item)
        }
        opacityItem.submenu = opacitySub
        menu.addItem(opacityItem)

        menu.addItem(.separator())
        menu.addItem(withTitle: L("关闭贴图 (双击 / Esc)", "Close (double-click / Esc)"), action: #selector(closePin), keyEquivalent: "").target = self

        NSMenu.popUpContextMenu(menu, with: event, for: contentView!)
    }

    @objc private func copyPinnedImage() {
        let pb = NSPasteboard.general
        pb.clearContents()
        if let tiff = pinnedImage.tiffRepresentation {
            pb.setData(tiff, forType: .tiff)
            if let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                pb.setData(png, forType: .png)
            }
        }
        ToastHUD.show(L("贴图已复制到剪贴板", "Copied to clipboard"), iconName: "checkmark.circle.fill")
    }

    @objc private func savePinnedImage() {
        do {
            let savedURL = try SaveSettings.savePNG(pinnedImage, prefix: "Trio_Pin")
            SoundSettings.playIfEnabled()
            let folderName = savedURL.deletingLastPathComponent().lastPathComponent
            ToastHUD.show(L("已保存至 \(folderName)/\(savedURL.lastPathComponent)", "Saved to \(folderName)/\(savedURL.lastPathComponent)"), iconName: "arrow.down.circle.fill", duration: 1.8)
        } catch {
            ToastHUD.show(L("保存失败：\(error.localizedDescription)", "Couldn't save: \(error.localizedDescription)"), iconName: "xmark.circle.fill", duration: 2.2)
        }
    }

    @objc private func resetSize() {
        zoomScale = 1.0
        let center = CGPoint(x: frame.midX, y: frame.midY)
        setFrame(
            CGRect(x: round(center.x - originalSize.width / 2), y: round(center.y - originalSize.height / 2), width: originalSize.width, height: originalSize.height),
            display: true
        )
    }

    @objc private func setOpacity(_ sender: NSMenuItem) {
        if let val = sender.representedObject as? Double {
            alphaValue = CGFloat(val)
        }
    }

    @objc private func closePin() {
        orderOut(nil)
        close()
        onClosed?(self)
    }
}

private final class PinnedContentView: NSView {
    var onDoubleClick: (() -> Void)?
    var onScrollZoom: ((CGFloat) -> Void)?
    var onRightClickMenu: ((NSEvent) -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        super.mouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) > 0.1 {
            onScrollZoom?(event.scrollingDeltaY)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClickMenu?(event)
    }
}
