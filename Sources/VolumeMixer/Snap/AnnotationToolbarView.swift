import AppKit

final class AnnotationToolbarView: NSView {
    // MARK: - Callbacks
    var onSelectTool: ((AnnotationTool) -> Void)?
    var onSelectColor: ((NSColor) -> Void)?
    var onSelectSize: ((StrokeSize) -> Void)?
    var onSelectMosaicStyle: ((MosaicStyle) -> Void)?
    var onSelectMosaicShape: ((MosaicShape) -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var onOCR: (() -> Void)?
    var onPin: (() -> Void)?
    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?
    var onConfirm: (() -> Void)?

    // MARK: - State
    private var activeTool: AnnotationTool = .none
    private var selectedColor: NSColor = WeChatPalette.red
    private var selectedSize: StrokeSize = .medium
    private var selectedMosaicStyle: MosaicStyle = .pixelate
    private var selectedMosaicShape: MosaicShape = .brush
    private var subBarAboveMain: Bool = false

    // MARK: - UI Containers
    private let mainBarContainer = NSVisualEffectView()
    private let subBarContainer = NSVisualEffectView()

    private var toolButtons: [AnnotationTool: ToolbarIconButton] = [:]
    private var undoButton: ToolbarIconButton!
    private var redoButton: ToolbarIconButton!
    private var ocrButton: ToolbarIconButton!

    private var sizeButtons: [StrokeSize: NSButton] = [:]
    private var colorButtons: [(NSColor, NSButton)] = []
    private var mosaicStyleSegment: NSSegmentedControl!
    private var mosaicShapeSegment: NSSegmentedControl!
    private var colorStack = NSStackView()
    private var mosaicControlsStack = NSStackView()

    private let mainBarHeight: CGFloat = 40
    private let subBarHeight: CGFloat = 36
    private let barGap: CGFloat = 6
    private let mainBarWidth: CGFloat = 532

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        self.wantsLayer = true
        self.appearance = NSAppearance(named: .darkAqua)
        setupMainBar()
        setupSubBar()
        subBarContainer.isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func preferredSize() -> CGSize {
        if activeTool == .none {
            return CGSize(width: mainBarWidth, height: mainBarHeight)
        } else {
            return CGSize(width: mainBarWidth, height: mainBarHeight + barGap + subBarHeight)
        }
    }

    func setSubBarPosition(aboveMain: Bool) {
        self.subBarAboveMain = aboveMain
        layoutBars()
    }

    func setActiveTool(_ tool: AnnotationTool) {
        self.activeTool = tool
        for (t, btn) in toolButtons {
            btn.isSelectedState = (t == tool)
        }
        let showSub = (tool != .none)
        subBarContainer.isHidden = !showSub
        colorStack.isHidden = (tool == .mosaic)
        mosaicControlsStack.isHidden = (tool != .mosaic)
        layoutBars()
    }

    func setOCRActive(_ active: Bool) {
        ocrButton.isSelectedState = active
    }

    func updateUndoRedo(canUndo: Bool, canRedo: Bool) {
        undoButton.isEnabled = canUndo
        undoButton.alphaValue = canUndo ? 1.0 : 0.35
        redoButton.isEnabled = canRedo
        redoButton.alphaValue = canRedo ? 1.0 : 0.35
    }

    override func layout() {
        super.layout()
        layoutBars()
    }

    private func layoutBars() {
        let showSub = (activeTool != .none)
        let subW: CGFloat = (activeTool == .mosaic) ? 396 : 292

        if !showSub {
            mainBarContainer.frame = CGRect(x: 0, y: 0, width: bounds.width, height: mainBarHeight)
            subBarContainer.isHidden = true
        } else {
            subBarContainer.isHidden = false
            if subBarAboveMain {
                mainBarContainer.frame = CGRect(x: 0, y: 0, width: bounds.width, height: mainBarHeight)
                subBarContainer.frame = CGRect(x: 0, y: mainBarHeight + barGap, width: subW, height: subBarHeight)
            } else {
                mainBarContainer.frame = CGRect(x: 0, y: subBarHeight + barGap, width: bounds.width, height: mainBarHeight)
                subBarContainer.frame = CGRect(x: 0, y: 0, width: subW, height: subBarHeight)
            }
        }
    }

    private func styleFloatingPill(_ view: NSVisualEffectView, cornerRadius: CGFloat = 9) {
        view.material = .hudWindow
        view.blendingMode = .withinWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.masksToBounds = true
        view.layer?.backgroundColor = NSColor(white: 0.13, alpha: 0.88).cgColor
        view.layer?.borderWidth = 0.75
        view.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
    }

    private func makeDivider() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.18).cgColor
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 1),
            v.heightAnchor.constraint(equalToConstant: 18)
        ])
        return v
    }

    // MARK: - Main Bar
    private func setupMainBar() {
        styleFloatingPill(mainBarContainer)
        addSubview(mainBarContainer)

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        mainBarContainer.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: mainBarContainer.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: mainBarContainer.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: mainBarContainer.centerYAnchor)
        ])

        let drawTools: [(AnnotationTool, String, String)] = [
            (.rectangle,  "rectangle",              L("框选（矩形）", "Rectangle")),
            (.ellipse,    "circle",                 L("椭圆", "Ellipse")),
            (.arrow,      "arrow.up.right",         L("箭头", "Arrow")),
            (.pen,        "scribble.variable",      L("画笔", "Pen")),
            (.mosaic,     "checkerboard.rectangle", L("马赛克 / 模糊打码", "Pixelate / blur")),
            (.text,       "textformat",             L("文字标注", "Text")),
            (.stepNumber, "1.circle",               L("序号标注", "Numbered step"))
        ]

        for (tool, symbol, tip) in drawTools {
            let btn = ToolbarIconButton(symbolName: symbol, tooltip: tip)
            btn.onClick = { [weak self] in
                self?.onSelectTool?(tool)
            }
            toolButtons[tool] = btn
            stack.addArrangedSubview(btn)
        }

        stack.addArrangedSubview(makeDivider())

        undoButton = ToolbarIconButton(symbolName: "arrow.uturn.backward", tooltip: L("撤销 (⌘Z)", "Undo (⌘Z)"))
        undoButton.onClick = { [weak self] in self?.onUndo?() }
        stack.addArrangedSubview(undoButton)

        redoButton = ToolbarIconButton(symbolName: "arrow.uturn.forward", tooltip: L("重做 (⇧⌘Z)", "Redo (⇧⌘Z)"))
        redoButton.onClick = { [weak self] in self?.onRedo?() }
        stack.addArrangedSubview(redoButton)

        stack.addArrangedSubview(makeDivider())

        ocrButton = ToolbarIconButton(symbolName: "text.viewfinder", tooltip: L("识别图中文字（可直接拖选复制）", "Recognize text (drag to select and copy)"))
        ocrButton.onClick = { [weak self] in self?.onOCR?() }
        stack.addArrangedSubview(ocrButton)

        let pinBtn = ToolbarIconButton(symbolName: "pin", tooltip: L("钉在屏幕上（贴图）", "Pin to screen"))
        pinBtn.onClick = { [weak self] in self?.onPin?() }
        stack.addArrangedSubview(pinBtn)

        let saveBtn = ToolbarIconButton(symbolName: "arrow.down.to.line", tooltip: L("保存截图 (⌘S)", "Save (⌘S)"))
        saveBtn.onClick = { [weak self] in self?.onSave?() }
        stack.addArrangedSubview(saveBtn)

        stack.addArrangedSubview(makeDivider())

        let cancelBtn = ToolbarIconButton(symbolName: "xmark", tooltip: L("取消截图 (Esc)", "Cancel (Esc)"), tintColor: NSColor(white: 0.88, alpha: 1))
        cancelBtn.onClick = { [weak self] in self?.onCancel?() }
        stack.addArrangedSubview(cancelBtn)

        let okBtn = ToolbarIconButton(symbolName: "checkmark", tooltip: L("完成并复制到剪贴板 (Enter)", "Done, copy to clipboard (Return)"), tintColor: WeChatPalette.green, weight: .bold)
        okBtn.onClick = { [weak self] in self?.onConfirm?() }
        stack.addArrangedSubview(okBtn)

        updateUndoRedo(canUndo: false, canRedo: false)
    }

    // MARK: - Sub Bar (Brush Size + Color Swatches / Mosaic Options)
    private func setupSubBar() {
        styleFloatingPill(subBarContainer, cornerRadius: 8)
        addSubview(subBarContainer)

        let root = NSStackView()
        root.orientation = .horizontal
        root.alignment = .centerY
        root.spacing = 8
        root.translatesAutoresizingMaskIntoConstraints = false
        subBarContainer.addSubview(root)

        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: subBarContainer.leadingAnchor, constant: 12),
            root.trailingAnchor.constraint(lessThanOrEqualTo: subBarContainer.trailingAnchor, constant: -10),
            root.centerYAnchor.constraint(equalTo: subBarContainer.centerYAnchor)
        ])

        // 3 Size Dots
        let sizeStack = NSStackView()
        sizeStack.orientation = .horizontal
        sizeStack.alignment = .centerY
        sizeStack.spacing = 6
        for sz in StrokeSize.allCases {
            let btn = SizeDotButton(dotDiameter: sz.dotDiameter)
            btn.isSelectedDot = (sz == selectedSize)
            btn.onClick = { [weak self] in
                guard let self = self else { return }
                self.selectedSize = sz
                for (k, b) in self.sizeButtons {
                    (b as? SizeDotButton)?.isSelectedDot = (k == sz)
                }
                self.onSelectSize?(sz)
            }
            sizeButtons[sz] = btn
            sizeStack.addArrangedSubview(btn)
        }
        root.addArrangedSubview(sizeStack)
        root.addArrangedSubview(makeDivider())

        // Color Swatches
        colorStack.orientation = .horizontal
        colorStack.alignment = .centerY
        colorStack.spacing = 7
        for color in WeChatPalette.colors {
            let btn = ColorSwatchButton(swatchColor: color)
            btn.isSelectedSwatch = (color == selectedColor)
            btn.onClick = { [weak self] in
                guard let self = self else { return }
                self.selectedColor = color
                for (c, b) in self.colorButtons {
                    (b as? ColorSwatchButton)?.isSelectedSwatch = (c == color)
                }
                self.onSelectColor?(color)
            }
            colorButtons.append((color, btn))
            colorStack.addArrangedSubview(btn)
        }
        root.addArrangedSubview(colorStack)

        // Mosaic Controls
        mosaicControlsStack.orientation = .horizontal
        mosaicControlsStack.alignment = .centerY
        mosaicControlsStack.spacing = 8

        mosaicStyleSegment = NSSegmentedControl(labels: [L("马赛克", "Pixelate"), L("模糊", "Blur"), L("涂黑", "Black out")], trackingMode: .selectOne, target: self, action: #selector(mosaicStyleChanged(_:)))
        mosaicStyleSegment.selectedSegment = 0
        mosaicStyleSegment.controlSize = .small
        mosaicControlsStack.addArrangedSubview(mosaicStyleSegment)

        mosaicShapeSegment = NSSegmentedControl(labels: [L("涂抹", "Brush"), L("框选", "Area")], trackingMode: .selectOne, target: self, action: #selector(mosaicShapeChanged(_:)))
        mosaicShapeSegment.selectedSegment = 0
        mosaicShapeSegment.controlSize = .small
        mosaicControlsStack.addArrangedSubview(mosaicShapeSegment)

        mosaicControlsStack.isHidden = true
        root.addArrangedSubview(mosaicControlsStack)
    }

    @objc private func mosaicStyleChanged(_ sender: NSSegmentedControl) {
        let style = MosaicStyle(rawValue: sender.selectedSegment) ?? .pixelate
        selectedMosaicStyle = style
        onSelectMosaicStyle?(style)
    }

    @objc private func mosaicShapeChanged(_ sender: NSSegmentedControl) {
        let shape = MosaicShape(rawValue: sender.selectedSegment) ?? .brush
        selectedMosaicShape = shape
        onSelectMosaicShape?(shape)
    }
}

// MARK: - Custom Toolbar Controls
final class ToolbarIconButton: NSButton {
    var onClick: (() -> Void)?
    private let baseTint: NSColor
    private var isHovered = false
    private var tracking: NSTrackingArea?

    var isSelectedState: Bool = false {
        didSet { updateAppearance() }
    }

    init(symbolName: String, tooltip: String, tintColor: NSColor = NSColor(white: 0.92, alpha: 1), weight: NSFont.Weight = .medium) {
        self.baseTint = tintColor
        super.init(frame: CGRect(x: 0, y: 0, width: 32, height: 30))
        self.isBordered = false
        self.bezelStyle = .regularSquare
        self.title = ""
        self.toolTip = tooltip
        self.wantsLayer = true
        self.layer?.cornerRadius = 6
        self.target = self
        self.action = #selector(clicked)

        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: tooltip) {
            self.image = img.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: weight))
        }
        self.contentTintColor = tintColor
        self.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 32),
            heightAnchor.constraint(equalToConstant: 30)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func clicked() {
        onClick?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    private func updateAppearance() {
        if isSelectedState {
            layer?.backgroundColor = WeChatPalette.green.withAlphaComponent(0.24).cgColor
            contentTintColor = WeChatPalette.green
        } else if isHovered && isEnabled {
            layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
            contentTintColor = baseTint
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            contentTintColor = baseTint
        }
    }
}

final class SizeDotButton: NSButton {
    var onClick: (() -> Void)?
    private let dotDiameter: CGFloat
    var isSelectedDot: Bool = false {
        didSet { needsDisplay = true }
    }

    init(dotDiameter: CGFloat) {
        self.dotDiameter = dotDiameter
        super.init(frame: CGRect(x: 0, y: 0, width: 22, height: 22))
        self.isBordered = false
        self.title = ""
        self.target = self
        self.action = #selector(clicked)
        self.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 22),
            heightAnchor.constraint(equalToConstant: 22)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func clicked() { onClick?() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = CGRect(
            x: (bounds.width - dotDiameter) / 2,
            y: (bounds.height - dotDiameter) / 2,
            width: dotDiameter,
            height: dotDiameter
        )
        ctx.setFillColor((isSelectedDot ? WeChatPalette.green : NSColor(white: 0.78, alpha: 1)).cgColor)
        ctx.fillEllipse(in: r)
    }
}

final class ColorSwatchButton: NSButton {
    var onClick: (() -> Void)?
    private let swatchColor: NSColor
    var isSelectedSwatch: Bool = false {
        didSet { needsDisplay = true }
    }

    init(swatchColor: NSColor) {
        self.swatchColor = swatchColor
        super.init(frame: CGRect(x: 0, y: 0, width: 20, height: 20))
        self.isBordered = false
        self.title = ""
        self.target = self
        self.action = #selector(clicked)
        self.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 20),
            heightAnchor.constraint(equalToConstant: 20)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func clicked() { onClick?() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let inner = bounds.insetBy(dx: 3, dy: 3)
        ctx.setFillColor(swatchColor.cgColor)
        ctx.fillEllipse(in: inner)

        if isSelectedSwatch {
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1.8)
            ctx.strokeEllipse(in: bounds.insetBy(dx: 1.2, dy: 1.2))
        } else {
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.35).cgColor)
            ctx.setLineWidth(0.8)
            ctx.strokeEllipse(in: inner)
        }
    }
}
