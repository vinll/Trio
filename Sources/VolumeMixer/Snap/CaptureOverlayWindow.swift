import AppKit

final class CaptureOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        self.setFrame(screen.frame, display: false)
        self.level = .screenSaver
        self.isOpaque = true
        self.backgroundColor = .clear
        self.hasShadow = false
        self.ignoresMouseEvents = false
        self.acceptsMouseMovedEvents = true
        self.isReleasedWhenClosed = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    }
}

/// Keeps lightweight borderless overlay windows pre-created and hidden per display,
/// eliminating WindowServer window-creation stalls on cold / post-idle capture.
@MainActor
final class OverlayWindowPool {
    static let shared = OverlayWindowPool()

    struct Entry {
        let window: CaptureOverlayWindow
        let view: CaptureOverlayView
    }

    private var entriesByDisplayID: [CGDirectDisplayID: Entry] = [:]

    private init() {}

    func warmUpForCurrentScreens() {
        for screen in NSScreen.screens {
            _ = entry(for: screen)
        }
    }

    func rebuild() {
        for entry in entriesByDisplayID.values {
            entry.view.clearCaptureResources()
            entry.window.orderOut(nil)
            entry.window.close()
        }
        entriesByDisplayID.removeAll()
        warmUpForCurrentScreens()
    }

    func entry(for screen: NSScreen) -> Entry {
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) ?? 0
        if let existing = entriesByDisplayID[displayID] {
            if existing.window.frame != screen.frame {
                existing.window.setFrame(screen.frame, display: false)
                existing.view.frame = CGRect(origin: .zero, size: screen.frame.size)
            }
            return existing
        }

        let window = CaptureOverlayWindow(screen: screen)
        let view = CaptureOverlayView(frame: CGRect(origin: .zero, size: screen.frame.size), screen: screen)
        view.autoresizingMask = [.width, .height]
        window.contentView = view

        let created = Entry(window: window, view: view)
        entriesByDisplayID[displayID] = created
        return created
    }

    func pruneDisconnectedScreens() {
        let liveIDs = Set(NSScreen.screens.compactMap { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID })
        for (id, entry) in entriesByDisplayID where !liveIDs.contains(id) {
            entry.view.clearCaptureResources()
            entry.window.orderOut(nil)
            entry.window.close()
            entriesByDisplayID.removeValue(forKey: id)
        }
    }
}

@MainActor
final class CaptureSession {
    private struct ScreenOverlay {
        let screen: NSScreen
        let window: CaptureOverlayWindow
        let view: CaptureOverlayView
    }

    private var overlays: [ScreenOverlay] = []
    private var activeIndex: Int = 0
    private var isSelectionLockedOnAnyScreen = false
    private var isClosed = false

    var onFinish: (() -> Void)?
    var onPinImage: ((NSImage, CGRect) -> Void)?

    init(captures: [DisplayCaptureResult]) {
        OverlayWindowPool.shared.pruneDisconnectedScreens()
        for (idx, capture) in captures.enumerated() {
            let entry = OverlayWindowPool.shared.entry(for: capture.screen)
            entry.view.configure(
                screen: capture.screen,
                screenshot: capture.image,
                detectedWindows: capture.detectedWindows
            )
            overlays.append(ScreenOverlay(screen: capture.screen, window: entry.window, view: entry.view))
            bindCallbacks(for: idx)
        }
    }

    private func bindCallbacks(for index: Int) {
        let overlay = overlays[index]
        let view = overlay.view
        let screen = overlay.screen

        view.onMouseEnteredScreen = { [weak self] in
            guard let self = self, !self.isSelectionLockedOnAnyScreen else { return }
            self.activateScreen(at: index)
        }

        view.onSelectionLockChanged = { [weak self] locked in
            guard let self = self else { return }
            self.isSelectionLockedOnAnyScreen = locked
            if locked {
                self.activateScreen(at: index)
            }
        }

        view.onCancel = { [weak self] in
            self?.close()
        }

        view.onCopyToClipboard = { [weak self] image in
            guard let self = self else { return }
            self.writeImageToPasteboard(image)
            SoundSettings.playIfEnabled()
            self.close()
            ToastHUD.show(L("已复制到剪贴板", "Copied to clipboard"), iconName: "checkmark.circle.fill")
        }

        view.onSaveToFile = { [weak self] image in
            guard let self = self else { return }
            self.saveImageDirectly(image)
        }

        view.onPinToScreen = { [weak self] image, localSelectionRect in
            guard let self = self else { return }
            let globalRect = CGRect(
                x: screen.frame.origin.x + localSelectionRect.origin.x,
                y: screen.frame.origin.y + localSelectionRect.origin.y,
                width: localSelectionRect.width,
                height: localSelectionRect.height
            )
            self.close()
            self.onPinImage?(image, globalRect)
        }

        view.onTriggerOCR = { [weak self] croppedCGImage, localSelectionRect in
            guard let self = self else { return }
            self.runInlineOCR(on: croppedCGImage, localSelectionRect: localSelectionRect, overlayIndex: index)
        }

        view.onCopyColor = { hex in
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(hex, forType: .string)
            ToastHUD.show(L("已复制色值 \(hex)", "Copied color \(hex)"), iconName: "eyedropper.halffull", duration: 1.1)
        }
    }

    private func activateScreen(at index: Int) {
        guard index >= 0 && index < overlays.count else { return }
        activeIndex = index
        for (i, ov) in overlays.enumerated() {
            ov.view.setActiveHoverScreen(i == index)
        }
        let target = overlays[index]
        target.window.makeKeyAndOrderFront(nil)
        target.window.makeFirstResponder(target.view)
    }

    func start() {
        guard !overlays.isEmpty else { return }

        let mouseLoc = NSEvent.mouseLocation
        let initialIndex = overlays.firstIndex(where: { NSMouseInRect(mouseLoc, $0.screen.frame, false) }) ?? 0

        for (i, ov) in overlays.enumerated() {
            ov.view.setActiveHoverScreen(i == initialIndex)
            ov.window.orderFrontRegardless()
        }

        activeIndex = initialIndex
        let primary = overlays[initialIndex]
        primary.view.updateHoverForCurrentMouse()
        NSApp.activate(ignoringOtherApps: true)
        primary.window.makeKeyAndOrderFront(nil)
        primary.window.makeFirstResponder(primary.view)
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        for ov in overlays {
            ov.view.onMouseEnteredScreen = nil
            ov.view.onSelectionLockChanged = nil
            ov.view.onCancel = nil
            ov.view.onCopyToClipboard = nil
            ov.view.onSaveToFile = nil
            ov.view.onPinToScreen = nil
            ov.view.onTriggerOCR = nil
            ov.view.onCopyColor = nil
            ov.view.clearCaptureResources()
            ov.window.orderOut(nil)
        }
        overlays.removeAll()
        NSCursor.arrow.set()
        onFinish?()
    }

    private func writeImageToPasteboard(_ image: NSImage) {
        let pb = NSPasteboard.general
        pb.clearContents()
        if let tiffData = image.tiffRepresentation {
            pb.setData(tiffData, forType: .tiff)
            if let rep = NSBitmapImageRep(data: tiffData),
               let pngData = rep.representation(using: .png, properties: [:]) {
                pb.setData(pngData, forType: .png)
            }
        }
    }

    private func saveImageDirectly(_ image: NSImage) {
        do {
            let savedURL = try SaveSettings.savePNG(image, prefix: "Trio")
            SoundSettings.playIfEnabled()
            self.close()
            let folderName = savedURL.deletingLastPathComponent().lastPathComponent
            ToastHUD.show(L("已保存至 \(folderName)/\(savedURL.lastPathComponent)", "Saved to \(folderName)/\(savedURL.lastPathComponent)"), iconName: "arrow.down.circle.fill", duration: 1.8)
        } catch {
            ToastHUD.show(L("保存失败：\(error.localizedDescription)", "Couldn't save: \(error.localizedDescription)"), iconName: "xmark.circle.fill", duration: 2.2)
        }
    }

    private func runInlineOCR(on cgImage: CGImage, localSelectionRect: CGRect, overlayIndex: Int) {
        OCRService.recognizeDocument(in: cgImage, selectionLocalRect: localSelectionRect) { [weak self] result in
            guard let self = self, !self.isClosed, overlayIndex < self.overlays.count else { return }
            let view = self.overlays[overlayIndex].view
            switch result {
            case .success(let doc):
                view.applyOCRDocument(doc)
            case .failure(let error):
                view.exitOCRMode()
                ToastHUD.show(L("文字识别失败：\(error.localizedDescription)", "Text recognition failed: \(error.localizedDescription)"), iconName: "xmark.circle.fill", duration: 2.0)
            }
        }
    }
}
