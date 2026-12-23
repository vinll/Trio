import AppKit
import CoreGraphics
import QuartzCore

// MARK: - Lightweight Dimension & Window Name Badge (~200x26pt, tiny backing store)
final class DimensionBadgeView: NSView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(white: 0.1, alpha: 0.84).cgColor

        label.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        label.textColor = .white
        label.alignment = .left
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Never in the way of a drag that starts on top of it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(text: String, anchorRect: CGRect, containerBounds: CGRect) {
        if label.stringValue != text {
            label.stringValue = text
            label.sizeToFit()
        }
        let padX: CGFloat = 10
        let padY: CGFloat = 5
        let badgeW = ceil(label.frame.width) + padX * 2
        let badgeH = ceil(label.frame.height) + padY * 2

        var bx = anchorRect.minX
        var by = anchorRect.maxY + 8
        if by + badgeH > containerBounds.height - 8 {
            by = max(10, anchorRect.maxY - badgeH - 10)
            bx = anchorRect.minX + 10
        }
        bx = min(max(10, bx), containerBounds.width - badgeW - 10)

        frame = CGRect(x: floor(bx), y: floor(by), width: badgeW, height: badgeH)
        label.frame = CGRect(x: padX, y: padY, width: ceil(label.frame.width), height: ceil(label.frame.height))
    }
}

// MARK: - GPU-Accelerated Magnifier Loupe (132x142pt, nearest-neighbor CALayer zoom)
final class MagnifierLoupeView: NSView {
    private let loupeW: CGFloat = 132
    private let zoomH: CGFloat = 96
    private let infoH: CGFloat = 46

    private let zoomLayer = CALayer()
    private let crosshairLayer = CAShapeLayer()
    private let infoLayer = CALayer()
    private let swatchLayer = CALayer()
    private let hexLabel = NSTextField(labelWithString: "#000000")
    private let coordLabel = NSTextField(labelWithString: "")

    private static let noActions: [String: CAAction] = [
        "contents": NSNull(),
        "bounds": NSNull(),
        "position": NSNull(),
        "backgroundColor": NSNull(),
        "path": NSNull()
    ]

    /// Never in the way of a drag that starts on top of it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: 132, height: 142))
        wantsLayer = true
        guard let root = layer else { return }
        root.cornerRadius = 8
        root.masksToBounds = true
        root.borderWidth = 1
        root.borderColor = NSColor.white.withAlphaComponent(0.45).cgColor
        root.actions = Self.noActions

        // Top zoomed pixel preview (100% GPU nearest-neighbor scaling)
        zoomLayer.frame = CGRect(x: 0, y: infoH, width: loupeW, height: zoomH)
        zoomLayer.magnificationFilter = .nearest
        zoomLayer.minificationFilter = .nearest
        zoomLayer.contentsGravity = .resize
        zoomLayer.actions = Self.noActions
        root.addSublayer(zoomLayer)

        // Green crosshair over zoom area
        let crossPath = CGMutablePath()
        crossPath.move(to: CGPoint(x: loupeW / 2, y: infoH))
        crossPath.addLine(to: CGPoint(x: loupeW / 2, y: infoH + zoomH))
        crossPath.move(to: CGPoint(x: 0, y: infoH + zoomH / 2))
        crossPath.addLine(to: CGPoint(x: loupeW, y: infoH + zoomH / 2))
        crosshairLayer.path = crossPath
        crosshairLayer.strokeColor = WeChatPalette.green.withAlphaComponent(0.85).cgColor
        crosshairLayer.lineWidth = 1.2
        crosshairLayer.actions = Self.noActions
        root.addSublayer(crosshairLayer)

        // Dark info footer
        infoLayer.frame = CGRect(x: 0, y: 0, width: loupeW, height: infoH)
        infoLayer.backgroundColor = NSColor(white: 0.12, alpha: 0.92).cgColor
        infoLayer.actions = Self.noActions
        root.addSublayer(infoLayer)

        // Color swatch
        swatchLayer.frame = CGRect(x: 8, y: infoH - 19, width: 12, height: 12)
        swatchLayer.borderWidth = 0.8
        swatchLayer.borderColor = NSColor.white.withAlphaComponent(0.7).cgColor
        swatchLayer.actions = Self.noActions
        root.addSublayer(swatchLayer)

        hexLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
        hexLabel.textColor = .white
        hexLabel.frame = CGRect(x: 26, y: infoH - 21, width: 98, height: 16)
        addSubview(hexLabel)

        coordLabel.font = NSFont.systemFont(ofSize: 9.5, weight: .regular)
        coordLabel.textColor = NSColor(white: 0.78, alpha: 1)
        coordLabel.frame = CGRect(x: 8, y: 5, width: 118, height: 14)
        addSubview(coordLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(
        at point: CGPoint,
        screenshot: CGImage,
        pixelScaleX: CGFloat,
        pixelScaleY: CGFloat,
        containerBounds: CGRect,
        sampleColor: (NSColor, String)
    ) {
        let totalH = zoomH + infoH
        var lx = point.x + 18
        var ly = point.y - totalH - 18
        if lx + loupeW > containerBounds.width - 8 {
            lx = point.x - loupeW - 18
        }
        if ly < 8 {
            ly = point.y + 18
        }
        frame = CGRect(x: floor(lx), y: floor(ly), width: loupeW, height: totalH)

        let sampleW = 15
        let sampleH = 11
        let centerPX = Int(round(point.x * pixelScaleX))
        let centerPY = Int(round((containerBounds.height - point.y) * pixelScaleY))
        let cropX = max(0, min(screenshot.width - sampleW, centerPX - sampleW / 2))
        let cropY = max(0, min(screenshot.height - sampleH, centerPY - sampleH / 2))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let cropped = screenshot.cropping(to: CGRect(x: cropX, y: cropY, width: sampleW, height: sampleH)) {
            zoomLayer.contents = cropped
        }
        swatchLayer.backgroundColor = sampleColor.0.cgColor
        CATransaction.commit()

        hexLabel.stringValue = sampleColor.1
        coordLabel.stringValue = "(\(Int(round(point.x))), \(Int(round(containerBounds.height - point.y))))  \(L("C 复制色值", "C copies color"))"
    }
}

// MARK: - Scoped Annotation & OCR Highlight Canvas (Sized ONLY to selectionRect, created lazily after selection!)
final class AnnotationCanvasView: NSView {
    var drawHandler: ((CGContext) -> Void)?

    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Transparent to mouse events; parent CaptureOverlayView handles all interactions
        return nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // Translate so parent draws in full-overlay screen-local coordinates seamlessly
        ctx.saveGState()
        ctx.translateBy(x: -frame.origin.x, y: -frame.origin.y)
        drawHandler?(ctx)
        ctx.restoreGState()
    }
}
