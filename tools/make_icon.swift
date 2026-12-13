// Draws the app icon and writes Resources/AppIcon.icns.
// Usage: swift tools/make_icon.swift <output-dir-for-iconset>
import AppKit
import CoreGraphics

let canvas: CGFloat = 1024

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func drawIcon(in ctx: CGContext) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!

    // macOS icon grid: 824 × 824 body centred on a 1024 canvas.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)

    // Drop shadow under the body.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
    ctx.addPath(shape)
    ctx.setFillColor(color(0x2B1B6E))
    ctx.fillPath()
    ctx.restoreGState()

    // Background gradient: deep indigo → violet → magenta.
    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    let bg = CGGradient(colorsSpace: space,
                        colors: [color(0x1E1B4B), color(0x4C1D95), color(0xA21CAF)] as CFArray,
                        locations: [0, 0.6, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 200, y: 100), end: CGPoint(x: 824, y: 924), options: [])

    // Soft highlight at the top.
    let glow = CGGradient(colorsSpace: space,
                          colors: [color(0xFFFFFF, 0.18), color(0xFFFFFF, 0)] as CFArray,
                          locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 960), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 960), endRadius: 620, options: [])
    ctx.restoreGState()

    // Three mixer faders, each at its own level.
    let xs: [CGFloat] = [322, 512, 702]
    let levels: [CGFloat] = [0.72, 0.38, 0.88]
    let fills: [(UInt32, UInt32)] = [(0x22D3EE, 0x3B82F6), (0x34D399, 0x10B981), (0xFBBF24, 0xF97316)]
    let trackBottom: CGFloat = 250, trackTop: CGFloat = 774, trackWidth: CGFloat = 46
    let knob = CGSize(width: 132, height: 78)

    for i in 0..<3 {
        let x = xs[i]
        let trackRect = CGRect(x: x - trackWidth / 2, y: trackBottom, width: trackWidth, height: trackTop - trackBottom)
        let track = CGPath(roundedRect: trackRect, cornerWidth: trackWidth / 2, cornerHeight: trackWidth / 2, transform: nil)

        ctx.addPath(track)
        ctx.setFillColor(color(0x000000, 0.28))
        ctx.fillPath()

        // Filled (active) part of the track.
        let knobY = trackBottom + (trackTop - trackBottom) * levels[i]
        ctx.saveGState()
        ctx.addPath(track)
        ctx.clip()
        ctx.clip(to: CGRect(x: trackRect.minX, y: trackBottom, width: trackWidth, height: knobY - trackBottom))
        let fill = CGGradient(colorsSpace: space, colors: [color(fills[i].1), color(fills[i].0)] as CFArray,
                              locations: [0, 1])!
        ctx.drawLinearGradient(fill, start: CGPoint(x: x, y: trackBottom), end: CGPoint(x: x, y: knobY), options: [])
        ctx.restoreGState()

        // Knob.
        let knobRect = CGRect(x: x - knob.width / 2, y: knobY - knob.height / 2, width: knob.width, height: knob.height)
        let knobPath = CGPath(roundedRect: knobRect, cornerWidth: 26, cornerHeight: 26, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: color(0x000000, 0.45))
        ctx.addPath(knobPath)
        ctx.setFillColor(color(0xFFFFFF))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(knobPath)
        ctx.clip()
        let sheen = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF), color(0xE4E4F0)] as CFArray,
                               locations: [0, 1])!
        ctx.drawLinearGradient(sheen, start: CGPoint(x: x, y: knobRect.maxY), end: CGPoint(x: x, y: knobRect.minY), options: [])
        ctx.restoreGState()

        // Grip line in the fader's colour.
        let grip = CGRect(x: x - 34, y: knobY - 6, width: 68, height: 12)
        ctx.addPath(CGPath(roundedRect: grip, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.setFillColor(color(fills[i].1))
        ctx.fillPath()
    }
}

func render(size: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(size) / canvas, y: CGFloat(size) / canvas)
    drawIcon(in: ctx)
    return rep
}

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        let png = render(size: base * scale).representation(using: .png, properties: [:])!
        try! png.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
    }
}
print("wrote \(outDir)")
