import AppKit
import CoreGraphics
import CoreImage
import QuartzCore

/// Zero-backing-store interactive overlay view:
/// - Does NOT override `draw(_:)`, so AppKit allocates ZERO full-screen 5K CPU backing store!
/// - All hover dimming, window snap borders, corner brackets, resize handles, and magnetic guides
///   are pure GPU `CAShapeLayer`s.
/// - `AnnotationCanvasView` is allocated lazily ONLY after selecting a region, sized strictly to `selectionRect`.
final class CaptureOverlayView: NSView {
    enum InteractionState {
        case hovering
        case draggingSelection
        case selected
    }

    enum DragHandle: CaseIterable {
        case topLeft, top, topRight
        case left, right
        case bottomLeft, bottom, bottomRight
        case moveBody
    }

    private static let disableLayerActions: [String: CAAction] = [
        "path": NSNull(),
        "bounds": NSNull(),
        "position": NSNull(),
        "contents": NSNull(),
        "hidden": NSNull(),
        "strokeColor": NSNull(),
        "fillColor": NSNull(),
        "lineWidth": NSNull()
    ]

    // MARK: - Callbacks
    var onMouseEnteredScreen: (() -> Void)?
    var onSelectionLockChanged: ((Bool) -> Void)?
    var onCancel: (() -> Void)?
    var onCopyToClipboard: ((NSImage) -> Void)?
    var onSaveToFile: ((NSImage) -> Void)?
    var onPinToScreen: ((NSImage, CGRect) -> Void)?
    var onTriggerOCR: ((CGImage, CGRect) -> Void)?
    var onCopyColor: ((String) -> Void)?

    // MARK: - Core Data (Mutable so windows & views can be reused across captures!)
    private var screenshot: CGImage?
    private var screen: NSScreen
    private var detectedWindows: [DetectedWindow] = []
    private var ciContext: CIContext { SharedImageResources.ciContext }
    private var pixelatedImage: CGImage?
    private var blurredImage: CGImage?

    // MARK: - GPU Layers (Zero CPU backing store!)
    private let screenshotLayer = CALayer()
    private let dimMaskLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let cornerBracketsLayer = CAShapeLayer()
    private let handlesLayer = CAShapeLayer()
    private let snapGuideLayer = CAShapeLayer()

    // MARK: - Lightweight Chrome Subviews
    private let dimensionBadgeView = DimensionBadgeView()
    private let loupeView = MagnifierLoupeView()
    private var annotationCanvasView: AnnotationCanvasView?

    // MARK: - Selection & Snapping State
    private var state: InteractionState = .hovering
    private var isActiveHoverScreen: Bool = true
    private var hoveredWindow: DetectedWindow?
    private var hoverWindowStack: [DetectedWindow] = []
    private var hoverStackIndex: Int = 0
    private var selectionRect: CGRect = .zero
    private var currentMousePoint: CGPoint = .zero
    private var mouseDownPoint: CGPoint = .zero
    private var isDraggingFromHover = false
    private var activeHandle: DragHandle?
    private var initialRectOnDrag: CGRect = .zero

    private var snapGuideX: CGFloat?
    private var snapGuideY: CGFloat?
    private let snapThreshold: CGFloat = 10.0
    private var verticalSnapCandidates: [CGFloat] = []
    private var horizontalSnapCandidates: [CGFloat] = []

    // MARK: - Annotation State
    private var activeTool: AnnotationTool = .none
    private var activeColor: NSColor = WeChatPalette.red
    private var activeSize: StrokeSize = .medium
    private var mosaicStyle: MosaicStyle = .pixelate
    private var mosaicShape: MosaicShape = .brush

    private var annotations: [AnnotationItem] = []
    private var redoStack: [AnnotationItem] = []
    private var activeAnnotation: AnnotationItem?
    private var stepCounter: Int = 1

    // MARK: - Inline Live-Text OCR State
    private var isOCRMode: Bool = false
    private var isOCRLoading: Bool = false
    private var ocrDocument: OCRDocument?
    private var ocrAnchorIndex: Int?
    private var ocrSelectedRange: ClosedRange<Int>?
    private var isDraggingOCRText: Bool = false
    private var hoveredOCRLineIndex: Int?
    private var ocrStatusBanner: OCRInlineStatusBanner?

    // MARK: - Inline Text Editor
    private var textEditorContainer: NSView?
    private var textEditorView: InlineAnnotationTextView?
    private var textEditorOrigin: CGPoint = .zero

    // MARK: - Floating Toolbar (lazily created on first selection)
    private var toolbarView: AnnotationToolbarView?

    // MARK: - Tracking Area
    private var trackingArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    /// The overlay appears before macOS has finished activating the app, and on a second display
    /// its window isn't key at all. Without this, AppKit spends the first mouse press on activating
    /// the window and the first drag selects nothing.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(frame: CGRect, screen: NSScreen) {
        self.screen = screen
        super.init(frame: frame)
        self.wantsLayer = true
        setupGPULayers()
        setupLightweightChrome()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupGPULayers() {
        guard let root = layer else { return }
        root.isOpaque = true
        root.actions = Self.disableLayerActions

        // 1. Frozen 5K screenshot layer (GPU zero-copy IOSurface)
        screenshotLayer.frame = bounds
        screenshotLayer.contentsGravity = .resize
        screenshotLayer.isOpaque = true
        screenshotLayer.actions = Self.disableLayerActions
        root.addSublayer(screenshotLayer)

        // 2. Dim mask with rectangular cutout (evenOdd GPU vector fill, 0 bytes backing store)
        dimMaskLayer.frame = bounds
        dimMaskLayer.fillRule = .evenOdd
        dimMaskLayer.fillColor = NSColor.black.withAlphaComponent(0.45).cgColor
        dimMaskLayer.actions = Self.disableLayerActions
        root.addSublayer(dimMaskLayer)

        // 3. Selection / Window snap green border
        borderLayer.frame = bounds
        borderLayer.fillColor = nil
        borderLayer.strokeColor = WeChatPalette.green.cgColor
        borderLayer.lineWidth = 3.5
        borderLayer.actions = Self.disableLayerActions
        root.addSublayer(borderLayer)

        // 4. White L-shaped corner brackets while hovering
        cornerBracketsLayer.frame = bounds
        cornerBracketsLayer.fillColor = nil
        cornerBracketsLayer.strokeColor = NSColor.white.withAlphaComponent(0.92).cgColor
        cornerBracketsLayer.lineWidth = 2.2
        cornerBracketsLayer.lineCap = .round
        cornerBracketsLayer.actions = Self.disableLayerActions
        root.addSublayer(cornerBracketsLayer)

        // 5. 8 circular resize handles while selected
        handlesLayer.frame = bounds
        handlesLayer.fillColor = NSColor.white.cgColor
        handlesLayer.strokeColor = WeChatPalette.green.cgColor
        handlesLayer.lineWidth = 1.5
        handlesLayer.actions = Self.disableLayerActions
        root.addSublayer(handlesLayer)

        // 6. Magnetic snap dashed guide lines
        snapGuideLayer.frame = bounds
        snapGuideLayer.fillColor = nil
        snapGuideLayer.strokeColor = WeChatPalette.blue.withAlphaComponent(0.9).cgColor
        snapGuideLayer.lineWidth = 1.2
        snapGuideLayer.lineDashPattern = [5, 4]
        snapGuideLayer.actions = Self.disableLayerActions
        root.addSublayer(snapGuideLayer)
    }

    private func setupLightweightChrome() {
        dimensionBadgeView.isHidden = true
        addSubview(dimensionBadgeView)

        loupeView.isHidden = true
        addSubview(loupeView)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        screenshotLayer.frame = bounds
        dimMaskLayer.frame = bounds
        borderLayer.frame = bounds
        cornerBracketsLayer.frame = bounds
        handlesLayer.frame = bounds
        snapGuideLayer.frame = bounds
        CATransaction.commit()
    }

    /// Reconfigures this reusable view with a fresh screen capture (zero window/layer recreation!)
    func configure(screen: NSScreen, screenshot: CGImage, detectedWindows: [DetectedWindow]) {
        self.screen = screen
        self.screenshot = screenshot
        self.detectedWindows = detectedWindows
        self.pixelatedImage = nil
        self.blurredImage = nil

        // Reset session state cleanly
        commitActiveTextEditorIfNeeded()
        state = .hovering
        hoveredWindow = nil
        hoverWindowStack = []
        hoverStackIndex = 0
        selectionRect = .zero
        isDraggingFromHover = false
        activeHandle = nil
        snapGuideX = nil
        snapGuideY = nil

        activeTool = .none
        annotations.removeAll(keepingCapacity: true)
        redoStack.removeAll(keepingCapacity: true)
        activeAnnotation = nil
        stepCounter = 1

        isOCRMode = false
        isOCRLoading = false
        ocrDocument = nil
        ocrAnchorIndex = nil
        ocrSelectedRange = nil
        isDraggingOCRText = false
        hoveredOCRLineIndex = nil

        toolbarView?.setActiveTool(.none)
        toolbarView?.setOCRActive(false)
        toolbarView?.isHidden = true
        ocrStatusBanner?.isHidden = true
        annotationCanvasView?.isHidden = true

        buildSnapCandidates()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        screenshotLayer.contents = screenshot
        screenshotLayer.contentsScale = screen.backingScaleFactor
        CATransaction.commit()

        refreshVisualChrome()
    }

    /// Releases heavy image references immediately when overlay hides so idle RAM stays minimal
    func clearCaptureResources() {
        commitActiveTextEditorIfNeeded()
        screenshot = nil
        pixelatedImage = nil
        blurredImage = nil
        detectedWindows.removeAll(keepingCapacity: false)
        annotations.removeAll(keepingCapacity: false)
        redoStack.removeAll(keepingCapacity: false)
        ocrDocument = nil

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        screenshotLayer.contents = nil
        dimMaskLayer.path = nil
        borderLayer.path = nil
        cornerBracketsLayer.path = nil
        handlesLayer.path = nil
        snapGuideLayer.path = nil
        CATransaction.commit()

        dimensionBadgeView.isHidden = true
        loupeView.isHidden = true
        toolbarView?.isHidden = true
        ocrStatusBanner?.isHidden = true
        annotationCanvasView?.isHidden = true
    }

    // MARK: - Visual Chrome Update (100% GPU Layers, < 0.3ms!)
    private func refreshVisualChrome() {
        let highlightRect: CGRect
        switch state {
        case .hovering:
            highlightRect = isActiveHoverScreen ? (hoveredWindow?.localRect ?? bounds) : .zero
        case .draggingSelection, .selected:
            highlightRect = selectionRect
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // 1. Even-odd dim mask
        let maskPath = CGMutablePath()
        maskPath.addRect(bounds)
        if highlightRect.width > 0 && highlightRect.height > 0 {
            maskPath.addRect(highlightRect)
        }
        dimMaskLayer.path = maskPath

        // 2. Border & Corner Brackets
        if highlightRect.width > 0 && highlightRect.height > 0 {
            if state == .hovering {
                let insetRect = highlightRect.insetBy(dx: 1.75, dy: 1.75)
                borderLayer.lineWidth = 3.5
                borderLayer.path = CGPath(rect: insetRect, transform: nil)

                let arm: CGFloat = min(22, min(insetRect.width, insetRect.height) * 0.25)
                let cPath = CGMutablePath()
                let corners: [(CGPoint, CGPoint, CGPoint)] = [
                    (CGPoint(x: insetRect.minX + 3, y: insetRect.maxY - 3 - arm), CGPoint(x: insetRect.minX + 3, y: insetRect.maxY - 3), CGPoint(x: insetRect.minX + 3 + arm, y: insetRect.maxY - 3)),
                    (CGPoint(x: insetRect.maxX - 3 - arm, y: insetRect.maxY - 3), CGPoint(x: insetRect.maxX - 3, y: insetRect.maxY - 3), CGPoint(x: insetRect.maxX - 3, y: insetRect.maxY - 3 - arm)),
                    (CGPoint(x: insetRect.minX + 3, y: insetRect.minY + 3 + arm), CGPoint(x: insetRect.minX + 3, y: insetRect.minY + 3), CGPoint(x: insetRect.minX + 3 + arm, y: insetRect.minY + 3)),
                    (CGPoint(x: insetRect.maxX - 3 - arm, y: insetRect.minY + 3), CGPoint(x: insetRect.maxX - 3, y: insetRect.minY + 3), CGPoint(x: insetRect.maxX - 3, y: insetRect.minY + 3 + arm))
                ]
                for (a, b, c) in corners {
                    cPath.move(to: a)
                    cPath.addLine(to: b)
                    cPath.addLine(to: c)
                }
                cornerBracketsLayer.path = cPath
            } else {
                borderLayer.lineWidth = 1.5
                borderLayer.path = CGPath(rect: highlightRect.insetBy(dx: 0.75, dy: 0.75), transform: nil)
                cornerBracketsLayer.path = nil
            }
        } else {
            borderLayer.path = nil
            cornerBracketsLayer.path = nil
        }

        // 3. Resize Handles
        if state == .selected && !isOCRMode {
            let hPath = CGMutablePath()
            for (_, hRect) in handleRects() {
                hPath.addEllipse(in: hRect.insetBy(dx: 1, dy: 1))
            }
            handlesLayer.path = hPath
        } else {
            handlesLayer.path = nil
        }

        // 4. Magnetic Snap Guide Lines
        if snapGuideX != nil || snapGuideY != nil {
            let gPath = CGMutablePath()
            if let gx = snapGuideX {
                gPath.move(to: CGPoint(x: gx, y: 0))
                gPath.addLine(to: CGPoint(x: gx, y: bounds.height))
            }
            if let gy = snapGuideY {
                gPath.move(to: CGPoint(x: 0, y: gy))
                gPath.addLine(to: CGPoint(x: bounds.width, y: gy))
            }
            snapGuideLayer.path = gPath
        } else {
            snapGuideLayer.path = nil
        }

        CATransaction.commit()

        // 5. Dimension & Window Name Badge
        if highlightRect.width > 0 && highlightRect.height > 0 && !isOCRMode {
            let w = Int(round(highlightRect.width * pixelScaleX))
            let h = Int(round(highlightRect.height * pixelScaleY))
            var parts: [String] = []
            if state == .hovering, let hw = hoveredWindow, !hw.ownerName.isEmpty {
                parts.append(hw.ownerName)
            }
            parts.append("\(w) × \(h)")
            if state == .hovering, let hw = hoveredWindow, !hw.ownerName.isEmpty {
                if hoverWindowStack.count > 1 {
                    parts.append(L("单击选中 · 滚轮/Tab切换(\(hoverStackIndex + 1)/\(hoverWindowStack.count))", "Click to select · Scroll/Tab to switch (\(hoverStackIndex + 1)/\(hoverWindowStack.count))"))
                } else {
                    parts.append(L("单击选中窗口", "Click to select window"))
                }
            }
            dimensionBadgeView.update(text: parts.joined(separator: "  ·  "), anchorRect: highlightRect, containerBounds: bounds)
            dimensionBadgeView.isHidden = false
        } else {
            dimensionBadgeView.isHidden = true
        }

        // 6. GPU Magnifier Loupe (active hover or dragging only)
        if ((state == .hovering && isActiveHoverScreen) || state == .draggingSelection), let img = screenshot {
            let colorInfo = samplePixelColor(at: currentMousePoint)
            loupeView.update(
                at: currentMousePoint,
                screenshot: img,
                pixelScaleX: pixelScaleX,
                pixelScaleY: pixelScaleY,
                containerBounds: bounds,
                sampleColor: colorInfo
            )
            loupeView.isHidden = false
        } else {
            loupeView.isHidden = true
        }

        // 7. Scoped Annotation Canvas (ONLY visible when selected & has annotations or OCR active)
        if state == .selected {
            let needsCanvas = !annotations.isEmpty || activeAnnotation != nil || isOCRMode
            if needsCanvas {
                let canvas = ensureAnnotationCanvas()
                if canvas.frame != selectionRect {
                    canvas.frame = selectionRect
                }
                canvas.isHidden = false
                canvas.needsDisplay = true
            } else {
                annotationCanvasView?.isHidden = true
            }
        } else {
            annotationCanvasView?.isHidden = true
        }
    }

    private func ensureAnnotationCanvas() -> AnnotationCanvasView {
        if let existing = annotationCanvasView { return existing }
        let canvas = AnnotationCanvasView(frame: selectionRect)
        canvas.drawHandler = { [weak self] ctx in
            guard let self = self else { return }
            self.drawAllAnnotations(in: ctx)
            if self.isOCRMode {
                self.drawInlineOCROverlay(in: ctx)
            }
        }
        // Keep annotation canvas below floating toolbar/badge/text editor
        addSubview(canvas, positioned: .below, relativeTo: dimensionBadgeView)
        annotationCanvasView = canvas
        return canvas
    }

    private func buildSnapCandidates() {
        var xs: Set<Int> = [0, Int(round(bounds.width))]
        var ys: Set<Int> = [0, Int(round(bounds.height))]
        let vis = screen.visibleFrame
        let visMinY = vis.minY - screen.frame.minY
        let visMaxY = vis.maxY - screen.frame.minY
        if visMinY > 1 && visMinY < bounds.height { ys.insert(Int(round(visMinY))) }
        if visMaxY > 1 && visMaxY < bounds.height { ys.insert(Int(round(visMaxY))) }

        for win in detectedWindows {
            xs.insert(Int(round(win.localRect.minX)))
            xs.insert(Int(round(win.localRect.maxX)))
            ys.insert(Int(round(win.localRect.minY)))
            ys.insert(Int(round(win.localRect.maxY)))
        }
        verticalSnapCandidates = xs.map { CGFloat($0) }.sorted()
        horizontalSnapCandidates = ys.map { CGFloat($0) }.sorted()
    }

    private func snapX(_ value: CGFloat, enabled: Bool) -> (CGFloat, CGFloat?) {
        guard enabled else { return (value, nil) }
        var best = value
        var bestDist = snapThreshold + 0.01
        var snapped: CGFloat? = nil
        for candidate in verticalSnapCandidates {
            let d = abs(candidate - value)
            if d < bestDist {
                bestDist = d
                best = candidate
                snapped = candidate
            }
        }
        return (best, snapped)
    }

    private func snapY(_ value: CGFloat, enabled: Bool) -> (CGFloat, CGFloat?) {
        guard enabled else { return (value, nil) }
        var best = value
        var bestDist = snapThreshold + 0.01
        var snapped: CGFloat? = nil
        for candidate in horizontalSnapCandidates {
            let d = abs(candidate - value)
            if d < bestDist {
                bestDist = d
                best = candidate
                snapped = candidate
            }
        }
        return (best, snapped)
    }

    func setActiveHoverScreen(_ active: Bool) {
        if isActiveHoverScreen != active {
            isActiveHoverScreen = active
            if active && state == .hovering {
                updateHoverForCurrentMouse()
            } else {
                refreshVisualChrome()
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    private func ensureToolbar() -> AnnotationToolbarView {
        if let existing = toolbarView { return existing }
        let bar = AnnotationToolbarView()
        bar.isHidden = true
        addSubview(bar)

        bar.onSelectTool = { [weak self] tool in
            guard let self = self else { return }
            self.commitActiveTextEditorIfNeeded()
            if self.isOCRMode {
                self.exitOCRMode()
            }
            if self.activeTool == tool {
                self.activeTool = .none
            } else {
                self.activeTool = tool
            }
            self.toolbarView?.setActiveTool(self.activeTool)
            self.layoutToolbar()
            self.updateCursor(at: self.currentMousePoint)
            self.refreshVisualChrome()
        }

        bar.onSelectColor = { [weak self] color in
            guard let self = self else { return }
            self.activeColor = color
            self.textEditorView?.textColor = color
            self.textEditorView?.insertionPointColor = color
        }

        bar.onSelectSize = { [weak self] size in
            guard let self = self else { return }
            self.activeSize = size
            self.textEditorView?.font = NSFont.systemFont(ofSize: size.fontSize, weight: .semibold)
            self.resizeTextEditorToFit()
        }

        bar.onSelectMosaicStyle = { [weak self] style in
            self?.mosaicStyle = style
        }

        bar.onSelectMosaicShape = { [weak self] shape in
            self?.mosaicShape = shape
        }

        bar.onUndo = { [weak self] in self?.performUndo() }
        bar.onRedo = { [weak self] in self?.performRedo() }
        bar.onOCR = { [weak self] in self?.toggleOCRMode() }
        bar.onPin = { [weak self] in self?.triggerPin() }
        bar.onSave = { [weak self] in self?.triggerSave() }
        bar.onCancel = { [weak self] in self?.onCancel?() }
        bar.onConfirm = { [weak self] in self?.triggerCopy() }

        self.toolbarView = bar
        return bar
    }

    private func ensureOCRStatusBanner() -> OCRInlineStatusBanner {
        if let existing = ocrStatusBanner { return existing }
        let banner = OCRInlineStatusBanner()
        banner.isHidden = true
        banner.onExit = { [weak self] in
            self?.exitOCRMode()
        }
        addSubview(banner)
        self.ocrStatusBanner = banner
        return banner
    }

    func updateHoverForCurrentMouse() {
        let globalMouse = NSEvent.mouseLocation
        let local = CGPoint(
            x: globalMouse.x - screen.frame.origin.x,
            y: globalMouse.y - screen.frame.origin.y
        )
        currentMousePoint = local
        updateHoveredWindow(at: local)
        refreshVisualChrome()
    }

    // MARK: - Inline OCR Mode Lifecycle
    private func toggleOCRMode() {
        if isOCRMode {
            exitOCRMode()
            return
        }
        commitActiveTextEditorIfNeeded()
        activeTool = .none
        let bar = ensureToolbar()
        bar.setActiveTool(.none)
        bar.setOCRActive(true)
        layoutToolbar()

        isOCRMode = true
        isOCRLoading = true
        ocrDocument = nil
        ocrSelectedRange = nil
        ocrAnchorIndex = nil

        let banner = ensureOCRStatusBanner()
        banner.setLoading(true)
        banner.isHidden = false
        layoutOCRStatusBanner()
        refreshVisualChrome()

        guard let cgImg = renderFinalCGImage() else {
            exitOCRMode()
            return
        }
        onTriggerOCR?(cgImg, selectionRect)
    }

    func applyOCRDocument(_ doc: OCRDocument) {
        guard isOCRMode else { return }
        isOCRLoading = false
        if doc.isEmpty {
            exitOCRMode()
            ToastHUD.show(L("未识别到图中文字", "No text found"), iconName: "text.viewfinder", duration: 1.4)
            return
        }
        ocrDocument = doc
        ocrStatusBanner?.setLoading(false, lineCount: doc.lines.count)
        layoutOCRStatusBanner()
        updateCursor(at: currentMousePoint)
        refreshVisualChrome()
    }

    func exitOCRMode() {
        isOCRMode = false
        isOCRLoading = false
        ocrDocument = nil
        ocrAnchorIndex = nil
        ocrSelectedRange = nil
        isDraggingOCRText = false
        hoveredOCRLineIndex = nil
        ocrStatusBanner?.isHidden = true
        toolbarView?.setOCRActive(false)
        updateCursor(at: currentMousePoint)
        refreshVisualChrome()
    }

    private func layoutOCRStatusBanner() {
        guard let banner = ocrStatusBanner else { return }
        let sz = banner.preferredSize()
        let margin: CGFloat = 10
        var x = selectionRect.midX - sz.width / 2
        x = max(margin, min(x, bounds.width - sz.width - margin))

        var y = selectionRect.maxY + 8
        if y + sz.height > bounds.height - margin {
            y = max(margin, selectionRect.maxY - sz.height - 10)
        }
        if let bar = toolbarView, !bar.isHidden, bar.frame.intersects(CGRect(x: x, y: y, width: sz.width, height: sz.height)) {
            y = max(margin, selectionRect.maxY - sz.height - 10)
        }
        banner.frame = CGRect(x: floor(x), y: floor(y), width: sz.width, height: sz.height)
    }

    private func copySelectedOCRText() {
        guard let doc = ocrDocument, let range = ocrSelectedRange else { return }
        let text = doc.text(for: range)
        guard !text.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        SoundSettings.playIfEnabled()
        ToastHUD.show(L("已复制选中文字（\(text.count) 字）", "Copied selection (\(text.count) characters)"), iconName: "doc.on.doc.fill", duration: 1.3)
    }

    private func copyAllOCRText() {
        guard let doc = ocrDocument, !doc.isEmpty else { return }
        let text = doc.fullText
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        SoundSettings.playIfEnabled()
        ToastHUD.show(L("已复制全部文字（\(text.count) 字）", "Copied all text (\(text.count) characters)"), iconName: "doc.on.doc.fill", duration: 1.3)
    }

    // MARK: - OCR Text Hit Testing & Character Mapping
    private func isPointOverOCRText(_ point: CGPoint) -> Bool {
        guard let doc = ocrDocument else { return false }
        return doc.lines.contains { $0.localRect.insetBy(dx: -6, dy: -4).contains(point) }
    }

    private func hitTestOCRLine(at point: CGPoint) -> OCRLine? {
        guard let doc = ocrDocument else { return nil }
        return doc.lines.first { $0.localRect.insetBy(dx: -6, dy: -4).contains(point) }
    }

    private func nearestOCRCharIndex(for point: CGPoint) -> Int? {
        guard let doc = ocrDocument, !doc.lines.isEmpty else { return nil }

        let matchingRows = doc.lines.filter { point.y >= $0.localRect.minY - 6 && point.y <= $0.localRect.maxY + 6 }
        let targetLine: OCRLine
        if !matchingRows.isEmpty {
            targetLine = matchingRows.min { a, b in
                horizontalDistance(from: point.x, to: a.localRect) < horizontalDistance(from: point.x, to: b.localRect)
            }!
        } else {
            targetLine = doc.lines.min { a, b in
                let dya = verticalDistance(from: point.y, to: a.localRect)
                let dyb = verticalDistance(from: point.y, to: b.localRect)
                if abs(dya - dyb) > 4 { return dya < dyb }
                return horizontalDistance(from: point.x, to: a.localRect) < horizontalDistance(from: point.x, to: b.localRect)
            }!
        }

        var bestIdx = targetLine.charStartIndex
        var bestDist = CGFloat.greatestFiniteMagnitude
        for i in targetLine.charStartIndex...targetLine.charEndIndex {
            let r = doc.chars[i].localRect
            let dist = abs(point.x - r.midX)
            if dist < bestDist {
                bestDist = dist
                bestIdx = i
            }
        }
        return bestIdx
    }

    private func horizontalDistance(from x: CGFloat, to rect: CGRect) -> CGFloat {
        if x < rect.minX { return rect.minX - x }
        if x > rect.maxX { return x - rect.maxX }
        return 0
    }

    private func verticalDistance(from y: CGFloat, to rect: CGRect) -> CGFloat {
        if y < rect.minY { return rect.minY - y }
        if y > rect.maxY { return y - rect.maxY }
        return 0
    }

    // MARK: - Window Hit Testing & Stacked Window Cycling
    private func updateHoveredWindow(at point: CGPoint, resetCycle: Bool = true) {
        var hits = detectedWindows.filter { $0.localRect.contains(point) }
        var deduped: [DetectedWindow] = []
        for w in hits {
            if !deduped.contains(where: { abs($0.localRect.minX - w.localRect.minX) <= 2 && abs($0.localRect.minY - w.localRect.minY) <= 2 && abs($0.localRect.width - w.localRect.width) <= 2 && abs($0.localRect.height - w.localRect.height) <= 2 }) {
                deduped.append(w)
            }
        }
        hits = deduped
        let fullScreenItem = DetectedWindow(windowID: 0, ownerName: L("全屏", "Full screen"), title: "", localRect: bounds)
        if !hits.contains(where: { $0.localRect.width >= bounds.width - 2 && $0.localRect.height >= bounds.height - 2 }) {
            hits.append(fullScreenItem)
        }

        let topChanged = hits.first?.windowID != hoverWindowStack.first?.windowID
        hoverWindowStack = hits
        if resetCycle && topChanged {
            hoverStackIndex = 0
        } else {
            hoverStackIndex = min(max(0, hoverStackIndex), max(0, hoverWindowStack.count - 1))
        }
        hoveredWindow = hoverWindowStack.isEmpty ? fullScreenItem : hoverWindowStack[hoverStackIndex]
    }

    private func cycleHoveredWindow(delta: Int) {
        guard state == .hovering, hoverWindowStack.count > 1 else { return }
        let count = hoverWindowStack.count
        hoverStackIndex = (hoverStackIndex + delta % count + count) % count
        hoveredWindow = hoverWindowStack[hoverStackIndex]
        refreshVisualChrome()
    }

    // MARK: - Coordinate Helpers
    private var pixelScaleX: CGFloat {
        guard let img = screenshot else { return screen.backingScaleFactor }
        return CGFloat(img.width) / max(1, bounds.width)
    }

    private var pixelScaleY: CGFloat {
        guard let img = screenshot else { return screen.backingScaleFactor }
        return CGFloat(img.height) / max(1, bounds.height)
    }

    private func clampPointToSelection(_ p: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(p.x, selectionRect.minX), selectionRect.maxX),
            y: min(max(p.y, selectionRect.minY), selectionRect.maxY)
        )
    }

    private func normalizedRect(from p1: CGPoint, to p2: CGPoint, square: Bool = false) -> CGRect {
        var dx = p2.x - p1.x
        var dy = p2.y - p1.y
        if square {
            let side = max(abs(dx), abs(dy))
            dx = dx >= 0 ? side : -side
            dy = dy >= 0 ? side : -side
        }
        let raw = CGRect(
            x: min(p1.x, p1.x + dx),
            y: min(p1.y, p1.y + dy),
            width: abs(dx),
            height: abs(dy)
        )
        return raw.intersection(bounds).integral
    }

    // MARK: - Mouse Events
    override func mouseEntered(with event: NSEvent) {
        if state == .hovering {
            onMouseEnteredScreen?()
            let point = convert(event.locationInWindow, from: nil)
            currentMousePoint = point
            updateHoveredWindow(at: point)
            NSCursor.crosshair.set()
            refreshVisualChrome()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if state == .hovering && isActiveHoverScreen && abs(event.scrollingDeltaY) > 1.5 {
            cycleHoveredWindow(delta: event.scrollingDeltaY < 0 ? 1 : -1)
            return
        }
        super.scrollWheel(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        currentMousePoint = point

        if state == .hovering {
            if !isActiveHoverScreen {
                onMouseEnteredScreen?()
            }
            updateHoveredWindow(at: point)
            NSCursor.crosshair.set()
            refreshVisualChrome()
        } else if state == .selected {
            if isOCRMode {
                let newHover = hitTestOCRLine(at: point)?.lineIndex
                if newHover != hoveredOCRLineIndex {
                    hoveredOCRLineIndex = newHover
                    annotationCanvasView?.needsDisplay = true
                }
            }
            updateCursor(at: point)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        currentMousePoint = point
        mouseDownPoint = point

        if let bar = toolbarView, !bar.isHidden, bar.frame.contains(point) { return }
        if let banner = ocrStatusBanner, !banner.isHidden, banner.frame.contains(point) { return }

        if let container = textEditorContainer, container.frame.contains(point) {
            return
        }

        if textEditorContainer != nil {
            commitActiveTextEditorIfNeeded()
            if activeTool != .text {
                return
            }
        }

        if state == .selected && isOCRMode {
            guard selectionRect.contains(point) else { return }
            guard let doc = ocrDocument, !doc.isEmpty else { return }

            if event.clickCount >= 3 {
                ocrSelectedRange = 0...(doc.chars.count - 1)
                isDraggingOCRText = false
                annotationCanvasView?.needsDisplay = true
                return
            }

            if event.clickCount == 2, let line = hitTestOCRLine(at: point) {
                ocrSelectedRange = line.charStartIndex...line.charEndIndex
                isDraggingOCRText = false
                annotationCanvasView?.needsDisplay = true
                return
            }

            if let idx = nearestOCRCharIndex(for: point) {
                ocrAnchorIndex = idx
                if isPointOverOCRText(point) {
                    ocrSelectedRange = idx...idx
                } else {
                    ocrSelectedRange = nil
                }
                isDraggingOCRText = true
                annotationCanvasView?.needsDisplay = true
            }
            return
        }

        switch state {
        case .hovering:
            isDraggingFromHover = false

        case .draggingSelection:
            break

        case .selected:
            if event.clickCount == 2 && activeTool == .none && selectionRect.contains(point) {
                triggerCopy()
                return
            }

            if activeTool != .none {
                guard selectionRect.contains(point) else { return }
                beginAnnotation(at: point)
            } else {
                if let handle = hitTestHandle(at: point) {
                    activeHandle = handle
                    initialRectOnDrag = selectionRect
                }
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        currentMousePoint = point

        if state == .selected && isOCRMode && isDraggingOCRText {
            guard let anchor = ocrAnchorIndex,
                  let current = nearestOCRCharIndex(for: clampPointToSelection(point)) else { return }
            ocrSelectedRange = min(anchor, current)...max(anchor, current)
            annotationCanvasView?.needsDisplay = true
            return
        }

        switch state {
        case .hovering:
            let dist = hypot(point.x - mouseDownPoint.x, point.y - mouseDownPoint.y)
            if dist > 4 {
                isDraggingFromHover = true
                state = .draggingSelection
                onSelectionLockChanged?(true)
                let isShift = event.modifierFlags.contains(.shift)
                let snapEnabled = !event.modifierFlags.contains(.option)
                let (sx, gx) = snapX(point.x, enabled: snapEnabled)
                let (sy, gy) = snapY(point.y, enabled: snapEnabled)
                snapGuideX = gx
                snapGuideY = gy
                let (ax, _) = snapX(mouseDownPoint.x, enabled: snapEnabled)
                let (ay, _) = snapY(mouseDownPoint.y, enabled: snapEnabled)
                selectionRect = normalizedRect(from: CGPoint(x: ax, y: ay), to: CGPoint(x: sx, y: sy), square: isShift)
                refreshVisualChrome()
            }

        case .draggingSelection:
            let isShift = event.modifierFlags.contains(.shift)
            let snapEnabled = !event.modifierFlags.contains(.option)
            let (sx, gx) = snapX(point.x, enabled: snapEnabled)
            let (sy, gy) = snapY(point.y, enabled: snapEnabled)
            snapGuideX = gx
            snapGuideY = gy
            let (ax, _) = snapX(mouseDownPoint.x, enabled: snapEnabled)
            let (ay, _) = snapY(mouseDownPoint.y, enabled: snapEnabled)
            selectionRect = normalizedRect(from: CGPoint(x: ax, y: ay), to: CGPoint(x: sx, y: sy), square: isShift)
            refreshVisualChrome()

        case .selected:
            if activeTool != .none {
                updateAnnotation(to: clampPointToSelection(point), shiftPressed: event.modifierFlags.contains(.shift))
                refreshVisualChrome()
            } else if let handle = activeHandle {
                let snapEnabled = !event.modifierFlags.contains(.option)
                resizeOrMoveSelection(handle: handle, to: point, snapEnabled: snapEnabled)
                layoutToolbar()
                refreshVisualChrome()
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        currentMousePoint = point

        if state == .selected && isOCRMode {
            if isDraggingOCRText {
                isDraggingOCRText = false
                let dragDist = hypot(point.x - mouseDownPoint.x, point.y - mouseDownPoint.y)
                if dragDist < 3 && !isPointOverOCRText(point) {
                    ocrSelectedRange = nil
                }
                annotationCanvasView?.needsDisplay = true
            }
            return
        }

        snapGuideX = nil
        snapGuideY = nil

        switch state {
        case .hovering:
            if !isDraggingFromHover, let target = hoveredWindow, target.localRect.width >= 8, target.localRect.height >= 8 {
                selectionRect = target.localRect
                onSelectionLockChanged?(true)
                enterSelectedState()
            }

        case .draggingSelection:
            if selectionRect.width >= 8 && selectionRect.height >= 8 {
                enterSelectedState()
            } else {
                selectionRect = .zero
                state = .hovering
                onSelectionLockChanged?(false)
                updateHoveredWindow(at: point)
                refreshVisualChrome()
            }

        case .selected:
            if activeTool != .none {
                finishAnnotation()
            }
            activeHandle = nil
            refreshVisualChrome()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        commitActiveTextEditorIfNeeded()
        if isOCRMode {
            exitOCRMode()
            return
        }
        if state == .selected {
            annotations.removeAll()
            redoStack.removeAll()
            stepCounter = 1
            activeTool = .none
            toolbarView?.setActiveTool(.none)
            toolbarView?.isHidden = true
            selectionRect = .zero
            state = .hovering
            onSelectionLockChanged?(false)
            let point = convert(event.locationInWindow, from: nil)
            currentMousePoint = point
            updateHoveredWindow(at: point)
            NSCursor.crosshair.set()
            refreshVisualChrome()
        } else {
            onCancel?()
        }
    }

    // MARK: - Keyboard Shortcuts
    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if event.keyCode == 53 {
            if textEditorContainer != nil {
                commitActiveTextEditorIfNeeded()
                return
            }
            if isOCRMode {
                if ocrSelectedRange != nil {
                    ocrSelectedRange = nil
                    annotationCanvasView?.needsDisplay = true
                } else {
                    exitOCRMode()
                }
                return
            }
            onCancel?()
            return
        }

        if (event.keyCode == 36 || event.keyCode == 76) && state == .selected {
            if isOCRMode && ocrSelectedRange != nil {
                copySelectedOCRText()
                return
            }
            commitActiveTextEditorIfNeeded()
            triggerCopy()
            return
        }

        if flags.contains(.command), let chars = event.charactersIgnoringModifiers?.lowercased() {
            if chars == "a" && isOCRMode, let doc = ocrDocument, !doc.isEmpty {
                ocrSelectedRange = 0...(doc.chars.count - 1)
                annotationCanvasView?.needsDisplay = true
                return
            }
            if chars == "z" && !isOCRMode {
                if flags.contains(.shift) {
                    performRedo()
                } else {
                    performUndo()
                }
                return
            }
            if chars == "c" && state == .selected {
                if isOCRMode {
                    if ocrSelectedRange != nil {
                        copySelectedOCRText()
                    } else {
                        copyAllOCRText()
                    }
                    return
                }
                commitActiveTextEditorIfNeeded()
                triggerCopy()
                return
            }
            if chars == "s" && state == .selected {
                commitActiveTextEditorIfNeeded()
                triggerSave()
                return
            }
        }

        if state == .hovering && event.keyCode == 48 {
            cycleHoveredWindow(delta: flags.contains(.shift) ? -1 : 1)
            return
        }

        if (state == .hovering || state == .draggingSelection),
           flags.isEmpty,
           event.charactersIgnoringModifiers?.lowercased() == "c" {
            let (_, hex) = samplePixelColor(at: currentMousePoint)
            onCopyColor?(hex)
            return
        }

        if state == .selected && activeTool == .none && !isOCRMode && textEditorContainer == nil {
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            switch event.keyCode {
            case 123: selectionRect.origin.x = max(0, selectionRect.origin.x - step)
            case 124: selectionRect.origin.x = min(bounds.width - selectionRect.width, selectionRect.origin.x + step)
            case 125: selectionRect.origin.y = max(0, selectionRect.origin.y - step)
            case 126: selectionRect.origin.y = min(bounds.height - selectionRect.height, selectionRect.origin.y + step)
            default:
                super.keyDown(with: event)
                return
            }
            layoutToolbar()
            refreshVisualChrome()
            return
        }

        super.keyDown(with: event)
    }

    private func enterSelectedState() {
        state = .selected
        let bar = ensureToolbar()
        bar.isHidden = false
        bar.updateUndoRedo(canUndo: !annotations.isEmpty, canRedo: !redoStack.isEmpty)
        layoutToolbar()
        updateCursor(at: currentMousePoint)
        refreshVisualChrome()
    }

    // MARK: - Selection Resize & Move
    private func handleRects() -> [(DragHandle, CGRect)] {
        let r = selectionRect
        let s: CGFloat = 10
        let half = s / 2
        return [
            (.topLeft,     CGRect(x: r.minX - half, y: r.maxY - half, width: s, height: s)),
            (.top,         CGRect(x: r.midX - half, y: r.maxY - half, width: s, height: s)),
            (.topRight,    CGRect(x: r.maxX - half, y: r.maxY - half, width: s, height: s)),
            (.left,        CGRect(x: r.minX - half, y: r.midY - half, width: s, height: s)),
            (.right,       CGRect(x: r.maxX - half, y: r.midY - half, width: s, height: s)),
            (.bottomLeft,  CGRect(x: r.minX - half, y: r.minY - half, width: s, height: s)),
            (.bottom,      CGRect(x: r.midX - half, y: r.minY - half, width: s, height: s)),
            (.bottomRight, CGRect(x: r.maxX - half, y: r.minY - half, width: s, height: s))
        ]
    }

    private func hitTestHandle(at point: CGPoint) -> DragHandle? {
        for (handle, rect) in handleRects() {
            if rect.insetBy(dx: -4, dy: -4).contains(point) {
                return handle
            }
        }
        if selectionRect.contains(point) {
            return .moveBody
        }
        return nil
    }

    private func updateCursor(at point: CGPoint) {
        if let bar = toolbarView, !bar.isHidden, bar.frame.contains(point) {
            NSCursor.arrow.set()
            return
        }
        if let banner = ocrStatusBanner, !banner.isHidden, banner.frame.contains(point) {
            NSCursor.arrow.set()
            return
        }
        if isOCRMode {
            if selectionRect.contains(point) && (isPointOverOCRText(point) || isDraggingOCRText) {
                NSCursor.iBeam.set()
            } else {
                NSCursor.arrow.set()
            }
            return
        }
        if activeTool == .text && selectionRect.contains(point) {
            NSCursor.iBeam.set()
            return
        }
        if activeTool != .none && selectionRect.contains(point) {
            NSCursor.crosshair.set()
            return
        }
        if let handle = hitTestHandle(at: point) {
            switch handle {
            case .left, .right: NSCursor.resizeLeftRight.set()
            case .top, .bottom: NSCursor.resizeUpDown.set()
            case .moveBody: NSCursor.openHand.set()
            default: NSCursor.crosshair.set()
            }
        } else {
            NSCursor.arrow.set()
        }
    }

    private func resizeOrMoveSelection(handle: DragHandle, to point: CGPoint, snapEnabled: Bool) {
        let dx = point.x - mouseDownPoint.x
        let dy = point.y - mouseDownPoint.y
        var r = initialRectOnDrag
        let minSize: CGFloat = 16
        var gx: CGFloat? = nil
        var gy: CGFloat? = nil

        switch handle {
        case .moveBody:
            var newX = min(max(0, r.origin.x + dx), bounds.width - r.width)
            var newY = min(max(0, r.origin.y + dy), bounds.height - r.height)
            if snapEnabled {
                let (sl, gl) = snapX(newX, enabled: true)
                let (sr, gr) = snapX(newX + r.width, enabled: true)
                if gl != nil && (gr == nil || abs(sl - newX) <= abs(sr - (newX + r.width))) {
                    newX = sl; gx = gl
                } else if gr != nil {
                    newX = sr - r.width; gx = gr
                }
                let (sb, gb) = snapY(newY, enabled: true)
                let (st, gt) = snapY(newY + r.height, enabled: true)
                if gb != nil && (gt == nil || abs(sb - newY) <= abs(st - (newY + r.height))) {
                    newY = sb; gy = gb
                } else if gt != nil {
                    newY = st - r.height; gy = gt
                }
            }
            r.origin.x = min(max(0, newX), bounds.width - r.width)
            r.origin.y = min(max(0, newY), bounds.height - r.height)
        case .left:
            let (snapped, g) = snapX(r.minX + dx, enabled: snapEnabled)
            gx = g
            let newMinX = min(max(0, snapped), r.maxX - minSize)
            r.size.width = r.maxX - newMinX
            r.origin.x = newMinX
        case .right:
            let (snapped, g) = snapX(r.maxX + dx, enabled: snapEnabled)
            gx = g
            let newMaxX = max(min(bounds.width, snapped), r.minX + minSize)
            r.size.width = newMaxX - r.minX
        case .bottom:
            let (snapped, g) = snapY(r.minY + dy, enabled: snapEnabled)
            gy = g
            let newMinY = min(max(0, snapped), r.maxY - minSize)
            r.size.height = r.maxY - newMinY
            r.origin.y = newMinY
        case .top:
            let (snapped, g) = snapY(r.maxY + dy, enabled: snapEnabled)
            gy = g
            let newMaxY = max(min(bounds.height, snapped), r.minY + minSize)
            r.size.height = newMaxY - r.minY
        case .topLeft:
            let (sx, g1) = snapX(r.minX + dx, enabled: snapEnabled)
            let (sy, g2) = snapY(r.maxY + dy, enabled: snapEnabled)
            gx = g1; gy = g2
            let newMinX = min(max(0, sx), r.maxX - minSize)
            let newMaxY = max(min(bounds.height, sy), r.minY + minSize)
            r = CGRect(x: newMinX, y: r.minY, width: r.maxX - newMinX, height: newMaxY - r.minY)
        case .topRight:
            let (sx, g1) = snapX(r.maxX + dx, enabled: snapEnabled)
            let (sy, g2) = snapY(r.maxY + dy, enabled: snapEnabled)
            gx = g1; gy = g2
            let newMaxX = max(min(bounds.width, sx), r.minX + minSize)
            let newMaxY = max(min(bounds.height, sy), r.minY + minSize)
            r = CGRect(x: r.minX, y: r.minY, width: newMaxX - r.minX, height: newMaxY - r.minY)
        case .bottomLeft:
            let (sx, g1) = snapX(r.minX + dx, enabled: snapEnabled)
            let (sy, g2) = snapY(r.minY + dy, enabled: snapEnabled)
            gx = g1; gy = g2
            let newMinX = min(max(0, sx), r.maxX - minSize)
            let newMinY = min(max(0, sy), r.maxY - minSize)
            r = CGRect(x: newMinX, y: newMinY, width: r.maxX - newMinX, height: r.maxY - newMinY)
        case .bottomRight:
            let (sx, g1) = snapX(r.maxX + dx, enabled: snapEnabled)
            let (sy, g2) = snapY(r.minY + dy, enabled: snapEnabled)
            gx = g1; gy = g2
            let newMaxX = max(min(bounds.width, sx), r.minX + minSize)
            let newMinY = min(max(0, sy), r.maxY - minSize)
            r = CGRect(x: r.minX, y: newMinY, width: newMaxX - r.minX, height: r.maxY - newMinY)
        }

        snapGuideX = gx
        snapGuideY = gy
        selectionRect = r.integral
    }

    // MARK: - Toolbar Layout
    private func layoutToolbar() {
        guard let bar = toolbarView else { return }
        let size = bar.preferredSize()
        let margin: CGFloat = 10

        var x = selectionRect.maxX - size.width
        x = max(margin, min(x, bounds.width - size.width - margin))

        var y: CGFloat
        if selectionRect.minY - size.height - 8 >= margin {
            y = selectionRect.minY - size.height - 8
            bar.setSubBarPosition(aboveMain: false)
        } else if selectionRect.maxY + size.height + 8 <= bounds.height - margin {
            y = selectionRect.maxY + 8
            bar.setSubBarPosition(aboveMain: true)
        } else {
            y = max(margin, selectionRect.minY + 12)
            bar.setSubBarPosition(aboveMain: true)
        }

        bar.frame = CGRect(x: floor(x), y: floor(y), width: size.width, height: size.height)
    }

    // MARK: - Annotations
    private func beginAnnotation(at point: CGPoint) {
        switch activeTool {
        case .none:
            break
        case .rectangle:
            activeAnnotation = .rectangle(rect: CGRect(origin: point, size: .zero), color: activeColor, lineWidth: activeSize.lineWidth)
        case .ellipse:
            activeAnnotation = .ellipse(rect: CGRect(origin: point, size: .zero), color: activeColor, lineWidth: activeSize.lineWidth)
        case .arrow:
            activeAnnotation = .arrow(start: point, end: point, color: activeColor, lineWidth: activeSize.lineWidth)
        case .pen:
            activeAnnotation = .pen(points: [point], color: activeColor, lineWidth: activeSize.lineWidth)
        case .mosaic:
            if mosaicShape == .brush {
                activeAnnotation = .mosaicBrush(points: [point], brushWidth: activeSize.mosaicWidth, style: mosaicStyle)
            } else {
                activeAnnotation = .mosaicRect(rect: CGRect(origin: point, size: .zero), style: mosaicStyle)
            }
        case .text:
            startTextEditor(at: point)
        case .stepNumber:
            let radius: CGFloat = activeSize == .small ? 11 : (activeSize == .medium ? 14 : 18)
            annotations.append(.stepNumber(center: point, number: stepCounter, color: activeColor, radius: radius))
            stepCounter += 1
            redoStack.removeAll()
            toolbarView?.updateUndoRedo(canUndo: !annotations.isEmpty, canRedo: false)
            refreshVisualChrome()
        }
    }

    private func updateAnnotation(to point: CGPoint, shiftPressed: Bool) {
        guard let current = activeAnnotation else { return }
        switch current {
        case .rectangle(_, let color, let lw):
            activeAnnotation = .rectangle(rect: normalizedRect(from: mouseDownPoint, to: point, square: shiftPressed), color: color, lineWidth: lw)
        case .ellipse(_, let color, let lw):
            activeAnnotation = .ellipse(rect: normalizedRect(from: mouseDownPoint, to: point, square: shiftPressed), color: color, lineWidth: lw)
        case .arrow(let start, _, let color, let lw):
            activeAnnotation = .arrow(start: start, end: point, color: color, lineWidth: lw)
        case .pen(var pts, let color, let lw):
            if let last = pts.last, hypot(point.x - last.x, point.y - last.y) >= 1.5 {
                pts.append(point)
                activeAnnotation = .pen(points: pts, color: color, lineWidth: lw)
            }
        case .mosaicBrush(var pts, let bw, let style):
            if let last = pts.last, hypot(point.x - last.x, point.y - last.y) >= 2.0 {
                pts.append(point)
                activeAnnotation = .mosaicBrush(points: pts, brushWidth: bw, style: style)
            }
        case .mosaicRect(_, let style):
            activeAnnotation = .mosaicRect(rect: normalizedRect(from: mouseDownPoint, to: point), style: style)
        case .text, .stepNumber:
            break
        }
    }

    private func finishAnnotation() {
        guard let item = activeAnnotation else { return }
        activeAnnotation = nil

        switch item {
        case .rectangle(let r, _, _), .ellipse(let r, _, _), .mosaicRect(let r, _):
            if r.width < 3 && r.height < 3 { return }
        case .arrow(let s, let e, _, _):
            if hypot(e.x - s.x, e.y - s.y) < 5 { return }
        default:
            break
        }

        annotations.append(item)
        redoStack.removeAll()
        toolbarView?.updateUndoRedo(canUndo: !annotations.isEmpty, canRedo: false)
    }

    // MARK: - Inline Text Editor
    private func startTextEditor(at point: CGPoint) {
        commitActiveTextEditorIfNeeded()

        let fontSize = activeSize.fontSize
        let minW: CGFloat = 120
        let minH: CGFloat = fontSize + 14

        let boxX = min(max(selectionRect.minX + 4, point.x), max(selectionRect.minX + 4, selectionRect.maxX - minW))
        let boxY = min(max(selectionRect.minY + 4, point.y - minH / 2), max(selectionRect.minY + 4, selectionRect.maxY - minH))
        textEditorOrigin = CGPoint(x: boxX, y: boxY)

        let container = NSView(frame: CGRect(x: boxX, y: boxY, width: minW, height: minH))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.28).cgColor
        container.layer?.cornerRadius = 4
        container.layer?.borderWidth = 1.2
        container.layer?.borderColor = WeChatPalette.green.cgColor

        let tv = InlineAnnotationTextView(frame: container.bounds.insetBy(dx: 4, dy: 3))
        tv.font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        tv.textColor = activeColor
        tv.insertionPointColor = activeColor
        tv.backgroundColor = .clear
        tv.drawsBackground = false
        tv.isRichText = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = true
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = CGSize(width: max(120, selectionRect.maxX - boxX - 16), height: CGFloat.greatestFiniteMagnitude)
        tv.onCommit = { [weak self] in
            self?.commitActiveTextEditorIfNeeded()
        }
        tv.onTextChange = { [weak self] in
            self?.resizeTextEditorToFit()
        }

        container.addSubview(tv)
        addSubview(container)
        textEditorContainer = container
        textEditorView = tv

        window?.makeFirstResponder(tv)
    }

    private func resizeTextEditorToFit() {
        guard let container = textEditorContainer, let tv = textEditorView,
              let layoutManager = tv.layoutManager, let textContainer = tv.textContainer else { return }
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        let maxW = max(120, selectionRect.maxX - container.frame.minX - 6)
        let newW = min(maxW, max(120, ceil(used.width) + 24))
        let newH = max(activeSize.fontSize + 14, ceil(used.height) + 12)
        let topY = container.frame.maxY
        let newY = max(selectionRect.minY + 2, topY - newH)
        container.frame = CGRect(x: container.frame.minX, y: newY, width: newW, height: newH)
        tv.frame = container.bounds.insetBy(dx: 4, dy: 3)
    }

    private func commitActiveTextEditorIfNeeded() {
        guard let container = textEditorContainer, let tv = textEditorView else { return }
        let rawText = tv.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let frame = container.frame
        container.removeFromSuperview()
        textEditorContainer = nil
        textEditorView = nil
        window?.makeFirstResponder(self)

        guard !rawText.isEmpty else { return }
        let origin = CGPoint(x: frame.minX + 6, y: frame.minY + 4)
        annotations.append(.text(origin: origin, text: rawText, color: activeColor, fontSize: activeSize.fontSize))
        redoStack.removeAll()
        toolbarView?.updateUndoRedo(canUndo: !annotations.isEmpty, canRedo: false)
        refreshVisualChrome()
    }

    // MARK: - Undo / Redo
    private func performUndo() {
        commitActiveTextEditorIfNeeded()
        guard let last = annotations.popLast() else { return }
        if case .stepNumber = last {
            stepCounter = max(1, stepCounter - 1)
        }
        redoStack.append(last)
        toolbarView?.updateUndoRedo(canUndo: !annotations.isEmpty, canRedo: !redoStack.isEmpty)
        refreshVisualChrome()
    }

    private func performRedo() {
        commitActiveTextEditorIfNeeded()
        guard let item = redoStack.popLast() else { return }
        if case .stepNumber = item {
            stepCounter += 1
        }
        annotations.append(item)
        toolbarView?.updateUndoRedo(canUndo: !annotations.isEmpty, canRedo: !redoStack.isEmpty)
        refreshVisualChrome()
    }

    // MARK: - Export Actions
    private func triggerCopy() {
        commitActiveTextEditorIfNeeded()
        guard let img = renderFinalImage() else { return }
        onCopyToClipboard?(img)
    }

    private func triggerSave() {
        commitActiveTextEditorIfNeeded()
        guard let img = renderFinalImage() else { return }
        onSaveToFile?(img)
    }

    private func triggerPin() {
        commitActiveTextEditorIfNeeded()
        guard let img = renderFinalImage() else { return }
        onPinToScreen?(img, selectionRect)
    }

    // MARK: - Image Compositing (100% WYSIWYG at Retina Resolution)
    private func renderFinalCGImage() -> CGImage? {
        guard let screenshot = screenshot, selectionRect.width >= 1, selectionRect.height >= 1 else { return nil }
        let sx = pixelScaleX
        let sy = pixelScaleY
        let pixelW = max(1, Int(round(selectionRect.width * sx)))
        let pixelH = max(1, Int(round(selectionRect.height * sy)))

        let colorSpace = screenshot.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        ctx.scaleBy(x: sx, y: sy)
        ctx.translateBy(x: -selectionRect.origin.x, y: -selectionRect.origin.y)

        ctx.draw(screenshot, in: bounds)

        ctx.saveGState()
        ctx.clip(to: selectionRect)
        drawAllAnnotations(in: ctx)
        ctx.restoreGState()

        return ctx.makeImage()
    }

    private func renderFinalImage() -> NSImage? {
        guard let cg = renderFinalCGImage() else { return nil }
        return NSImage(cgImage: cg, size: selectionRect.size)
    }

    // MARK: - Anti-AI High-Privacy Mosaic & Heavy Blur (Lazily generated ONLY if mosaic tool is used)
    private func getPixelatedImage() -> CGImage? {
        if let existing = pixelatedImage { return existing }
        guard let screenshot = screenshot else { return nil }
        let ciImage = CIImage(cgImage: screenshot)
        var working = ciImage.clampedToExtent()
        if let blur = CIFilter(name: "CIGaussianBlur") {
            blur.setValue(working, forKey: kCIInputImageKey)
            blur.setValue(max(5.5, 5.5 * pixelScaleX), forKey: kCIInputRadiusKey)
            if let blurred = blur.outputImage {
                working = blurred
            }
        }
        guard let pix = CIFilter(name: "CIPixellate") else { return nil }
        pix.setValue(working, forKey: kCIInputImageKey)
        pix.setValue(max(24.0, 24.0 * pixelScaleX), forKey: kCIInputScaleKey)
        guard let output = pix.outputImage?.cropped(to: ciImage.extent) else { return nil }
        let cg = ciContext.createCGImage(output, from: ciImage.extent)
        pixelatedImage = cg
        return cg
    }

    private func getBlurredImage() -> CGImage? {
        if let existing = blurredImage { return existing }
        guard let screenshot = screenshot else { return nil }
        let ciImage = CIImage(cgImage: screenshot)
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(ciImage.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(max(28.0, 28.0 * pixelScaleX), forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: ciImage.extent) else { return nil }
        let cg = ciContext.createCGImage(output, from: ciImage.extent)
        blurredImage = cg
        return cg
    }

    // MARK: - Pixel Color Sampler (Uses native screenshot colorspace to avoid ColorSync stall!)
    private func samplePixelColor(at point: CGPoint) -> (NSColor, String) {
        guard let screenshot = screenshot else { return (.black, "#000000") }
        let px = Int(min(max(0, point.x * pixelScaleX), CGFloat(screenshot.width - 1)))
        let py = Int(min(max(0, (bounds.height - point.y) * pixelScaleY), CGFloat(screenshot.height - 1)))

        var pixel: [UInt8] = [0, 0, 0, 255]
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        if let ctx = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let cropped = screenshot.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)) {
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }

        let r = pixel[0], g = pixel[1], b = pixel[2]
        let hex = String(format: "#%02X%02X%02X", r, g, b)
        let color = NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
        return (color, hex)
    }

    // MARK: - Scoped Drawing Helpers (Only called inside AnnotationCanvasView & renderFinalCGImage!)
    private func drawInlineOCROverlay(in ctx: CGContext) {
        guard let doc = ocrDocument, !doc.isEmpty else { return }

        ctx.saveGState()
        for line in doc.lines {
            let r = line.localRect.insetBy(dx: -2, dy: -1)
            let path = CGPath(roundedRect: r, cornerWidth: 3, cornerHeight: 3, transform: nil)
            ctx.addPath(path)
            if hoveredOCRLineIndex == line.lineIndex {
                ctx.setFillColor(WeChatPalette.blue.withAlphaComponent(0.14).cgColor)
            } else {
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.08).cgColor)
            }
            ctx.fillPath()

            if hoveredOCRLineIndex == line.lineIndex {
                ctx.addPath(path)
                ctx.setStrokeColor(WeChatPalette.blue.withAlphaComponent(0.45).cgColor)
                ctx.setLineWidth(0.8)
                ctx.strokePath()
            }
        }

        if let range = ocrSelectedRange {
            let lo = max(0, range.lowerBound)
            let hi = min(doc.chars.count - 1, range.upperBound)
            if lo <= hi {
                var lineRects: [Int: CGRect] = [:]
                for i in lo...hi {
                    let c = doc.chars[i]
                    if let existing = lineRects[c.lineIndex] {
                        lineRects[c.lineIndex] = existing.union(c.localRect)
                    } else {
                        lineRects[c.lineIndex] = c.localRect
                    }
                }

                let selectionBlue = NSColor.systemBlue.withAlphaComponent(0.38).cgColor
                for (_, rect) in lineRects {
                    let padded = rect.insetBy(dx: -1.5, dy: -1.5)
                    let path = CGPath(roundedRect: padded, cornerWidth: 3, cornerHeight: 3, transform: nil)
                    ctx.addPath(path)
                    ctx.setFillColor(selectionBlue)
                    ctx.fillPath()
                }
            }
        }
        ctx.restoreGState()
    }

    private func drawAllAnnotations(in ctx: CGContext) {
        for item in annotations {
            drawAnnotation(item, in: ctx)
        }
        if let active = activeAnnotation {
            drawAnnotation(active, in: ctx)
        }
    }

    private func drawAnnotation(_ item: AnnotationItem, in ctx: CGContext) {
        switch item {
        case .rectangle(let rect, let color, let lw):
            ctx.saveGState()
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lw)
            ctx.setLineJoin(.round)
            let path = CGPath(roundedRect: rect, cornerWidth: 2, cornerHeight: 2, transform: nil)
            ctx.addPath(path)
            ctx.strokePath()
            ctx.restoreGState()

        case .ellipse(let rect, let color, let lw):
            ctx.saveGState()
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lw)
            ctx.strokeEllipse(in: rect)
            ctx.restoreGState()

        case .arrow(let start, let end, let color, let lw):
            drawWeChatArrow(from: start, to: end, color: color, lineWidth: lw, in: ctx)

        case .pen(let points, let color, let lw):
            guard points.count >= 2 else { return }
            ctx.saveGState()
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lw)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            let path = smoothPath(from: points)
            ctx.addPath(path)
            ctx.strokePath()
            ctx.restoreGState()

        case .mosaicBrush(let points, let bw, let style):
            guard !points.isEmpty else { return }
            let strokePath: CGPath
            if points.count == 1 {
                let p = points[0]
                strokePath = CGPath(ellipseIn: CGRect(x: p.x - bw / 2, y: p.y - bw / 2, width: bw, height: bw), transform: nil)
            } else {
                let raw = smoothPath(from: points)
                strokePath = raw.copy(strokingWithWidth: bw, lineCap: .round, lineJoin: .round, miterLimit: 10)
            }
            ctx.saveGState()
            if style == .solid {
                ctx.addPath(strokePath)
                ctx.setFillColor(NSColor(white: 0.08, alpha: 1.0).cgColor)
                ctx.fillPath()
            } else if let mosImg = (style == .pixelate ? getPixelatedImage() : getBlurredImage()) {
                ctx.addPath(strokePath)
                ctx.clip()
                ctx.draw(mosImg, in: bounds)
            }
            ctx.restoreGState()

        case .mosaicRect(let rect, let style):
            guard rect.width > 1, rect.height > 1 else { return }
            ctx.saveGState()
            if style == .solid {
                ctx.setFillColor(NSColor(white: 0.08, alpha: 1.0).cgColor)
                ctx.fill(rect)
            } else if let mosImg = (style == .pixelate ? getPixelatedImage() : getBlurredImage()) {
                ctx.clip(to: rect)
                ctx.draw(mosImg, in: bounds)
            }
            ctx.restoreGState()

        case .text(let origin, let text, let color, let fontSize):
            ctx.saveGState()
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
            shadow.shadowBlurRadius = 2
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: color,
                .shadow: shadow
            ]
            (text as NSString).draw(at: origin, withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
            ctx.restoreGState()

        case .stepNumber(let center, let number, let color, let radius):
            ctx.saveGState()
            let circleRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: circleRect)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1.8)
            ctx.strokeEllipse(in: circleRect)

            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            let str = "\(number)" as NSString
            let font = NSFont.systemFont(ofSize: radius * 1.15, weight: .bold)
            let textColor: NSColor = (color == WeChatPalette.white || color == WeChatPalette.yellow) ? .black : .white
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: textColor
            ]
            let sz = str.size(withAttributes: attrs)
            str.draw(at: CGPoint(x: center.x - sz.width / 2, y: center.y - sz.height / 2), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
            ctx.restoreGState()
        }
    }

    private func drawWeChatArrow(from start: CGPoint, to end: CGPoint, color: NSColor, lineWidth: CGFloat, in ctx: CGContext) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 3 else { return }

        let ux = dx / length
        let uy = dy / length
        let px = -uy
        let py = ux

        let headLength = min(length * 0.48, max(15, lineWidth * 4.5))
        let headHalfWidth = headLength * 0.44
        let neckHalfWidth = max(1.8, lineWidth * 0.72)
        let tailHalfWidth = max(0.8, lineWidth * 0.24)

        let neckDist = headLength * 0.76
        let neckX = end.x - ux * neckDist
        let neckY = end.y - uy * neckDist
        let wingX = end.x - ux * headLength
        let wingY = end.y - uy * headLength

        let path = CGMutablePath()
        path.move(to: CGPoint(x: start.x + px * tailHalfWidth, y: start.y + py * tailHalfWidth))
        path.addLine(to: CGPoint(x: neckX + px * neckHalfWidth, y: neckY + py * neckHalfWidth))
        path.addLine(to: CGPoint(x: wingX + px * headHalfWidth, y: wingY + py * headHalfWidth))
        path.addLine(to: end)
        path.addLine(to: CGPoint(x: wingX - px * headHalfWidth, y: wingY - py * headHalfWidth))
        path.addLine(to: CGPoint(x: neckX - px * neckHalfWidth, y: neckY - py * neckHalfWidth))
        path.addLine(to: CGPoint(x: start.x - px * tailHalfWidth, y: start.y - py * tailHalfWidth))
        path.closeSubpath()

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(color.cgColor)
        ctx.fillPath()
        ctx.restoreGState()
    }

    private func smoothPath(from points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }
        for i in 1..<(points.count - 1) {
            let mid = CGPoint(
                x: (points[i].x + points[i + 1].x) / 2,
                y: (points[i].y + points[i + 1].y) / 2
            )
            path.addQuadCurve(to: mid, control: points[i])
        }
        if let last = points.last {
            path.addLine(to: last)
        }
        return path
    }
}

// MARK: - Compact Inline OCR Top Status Pill (Keyboard-First, Zero Clutter)
private final class OCRInlineStatusBanner: NSVisualEffectView {
    var onExit: (() -> Void)?

    private let spinner = NSProgressIndicator()
    private let label = NSTextField(labelWithString: L("正在识别图中文字...", "Recognizing text…"))
    private let exitBtn = NSButton()
    private let stack = NSStackView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(white: 0.13, alpha: 0.90).cgColor
        layer?.borderWidth = 0.75
        layer?.borderColor = WeChatPalette.green.withAlphaComponent(0.5).cgColor

        spinner.style = .spinning
        spinner.controlSize = .small

        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.textColor = .white

        exitBtn.isBordered = false
        exitBtn.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: L("退出文字识别", "Exit text recognition"))
        exitBtn.contentTintColor = NSColor(white: 0.8, alpha: 1)
        exitBtn.target = self
        exitBtn.action = #selector(exitClicked)
        exitBtn.toolTip = L("退出文字识别 (Esc)", "Exit text recognition (Esc)")

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(spinner)
        stack.addArrangedSubview(label)
        stack.addArrangedSubview(exitBtn)

        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setLoading(_ loading: Bool, lineCount: Int = 0) {
        if loading {
            spinner.isHidden = false
            spinner.startAnimation(nil)
            label.stringValue = OCRService.isReady
                ? L("正在识别图中文字...", "Recognizing text…") : L("正在准备文字识别，首次使用约需半分钟，请稍候...", "Preparing text recognition. The first time takes about 30 seconds…")
        } else {
            spinner.stopAnimation(nil)
            spinner.isHidden = true
            label.stringValue = L("直接拖选图中文字 · ⌘C 复制 · ⌘A 全选", "Drag to select text · ⌘C Copy · ⌘A Select all")
        }
    }

    func preferredSize() -> CGSize {
        let w = stack.fittingSize.width + 26
        return CGSize(width: max(180, ceil(w)), height: 32)
    }

    @objc private func exitClicked() { onExit?() }
}

// MARK: - Inline TextView Supporting Chinese IME Cleanly
final class InlineAnnotationTextView: NSTextView {
    var onCommit: (() -> Void)?
    var onTextChange: (() -> Void)?

    override func didChangeText() {
        super.didChangeText()
        onTextChange?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 && event.modifierFlags.contains(.command) {
            onCommit?()
            return
        }
        if event.keyCode == 53 {
            onCommit?()
            return
        }
        super.keyDown(with: event)
        onTextChange?()
    }
}
