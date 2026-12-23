import AppKit
import CoreGraphics

enum AnnotationTool: Equatable {
    case none
    case rectangle
    case ellipse
    case arrow
    case pen
    case mosaic
    case text
    case stepNumber
}

enum MosaicStyle: Int, Equatable {
    case pixelate = 0
    case blur = 1
    case solid = 2
}

enum MosaicShape: Int, Equatable {
    case brush = 0
    case rect = 1
}

enum StrokeSize: Int, CaseIterable {
    case small = 0
    case medium = 1
    case large = 2

    var lineWidth: CGFloat {
        switch self {
        case .small: return 2.5
        case .medium: return 4.5
        case .large: return 7.5
        }
    }

    var mosaicWidth: CGFloat {
        switch self {
        case .small: return 22
        case .medium: return 36
        case .large: return 54
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .small: return 15
        case .medium: return 21
        case .large: return 28
        }
    }

    var dotDiameter: CGFloat {
        switch self {
        case .small: return 6
        case .medium: return 10
        case .large: return 14
        }
    }
}

struct WeChatPalette {
    static let green = NSColor(srgbRed: 0.027, green: 0.757, blue: 0.376, alpha: 1.0) // #07C160
    static let red = NSColor(srgbRed: 0.980, green: 0.318, blue: 0.318, alpha: 1.0)   // #FA5151
    static let yellow = NSColor(srgbRed: 1.000, green: 0.765, blue: 0.000, alpha: 1.0)// #FFC300
    static let blue = NSColor(srgbRed: 0.063, green: 0.682, blue: 1.000, alpha: 1.0)  // #10AEFF
    static let white = NSColor(srgbRed: 1.000, green: 1.000, blue: 1.000, alpha: 1.0) // #FFFFFF
    static let black = NSColor(srgbRed: 0.100, green: 0.100, blue: 0.100, alpha: 1.0) // #191919

    static let colors: [NSColor] = [red, yellow, green, blue, white, black]
}

struct DetectedWindow {
    let windowID: CGWindowID
    let ownerName: String
    let title: String
    /// Window rect in the overlay view's local Cocoa coordinate space (origin bottom-left)
    let localRect: CGRect
}

enum AnnotationItem {
    case rectangle(rect: CGRect, color: NSColor, lineWidth: CGFloat)
    case ellipse(rect: CGRect, color: NSColor, lineWidth: CGFloat)
    case arrow(start: CGPoint, end: CGPoint, color: NSColor, lineWidth: CGFloat)
    case pen(points: [CGPoint], color: NSColor, lineWidth: CGFloat)
    case mosaicBrush(points: [CGPoint], brushWidth: CGFloat, style: MosaicStyle)
    case mosaicRect(rect: CGRect, style: MosaicStyle)
    case text(origin: CGPoint, text: String, color: NSColor, fontSize: CGFloat)
    case stepNumber(center: CGPoint, number: Int, color: NSColor, radius: CGFloat)
}

struct OCRChar {
    let character: Character
    let lineIndex: Int
    /// Bounding rect in overlay view local Cocoa coordinates (bottom-left origin)
    let localRect: CGRect
}

struct OCRLine {
    let lineIndex: Int
    let text: String
    /// Full line rect in overlay view local Cocoa coordinates
    let localRect: CGRect
    /// Range into the flat `chars` array
    let charStartIndex: Int
    let charEndIndex: Int
}

struct OCRDocument {
    let lines: [OCRLine]
    let chars: [OCRChar]

    var isEmpty: Bool { chars.isEmpty }

    var fullText: String {
        lines.map { $0.text }.joined(separator: "\n")
    }

    func text(for range: ClosedRange<Int>) -> String {
        guard !chars.isEmpty else { return "" }
        let lo = max(0, range.lowerBound)
        let hi = min(chars.count - 1, range.upperBound)
        guard lo <= hi else { return "" }

        var result = ""
        var prevLine = chars[lo].lineIndex
        for i in lo...hi {
            let c = chars[i]
            if c.lineIndex != prevLine {
                result.append("\n")
                prevLine = c.lineIndex
            }
            result.append(c.character)
        }
        return result
    }
}

struct HotkeyConfig: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32 // Carbon modifier flags

    /// Default WeChat Mac screenshot shortcut: Control + Command + A
    static let defaultConfig = HotkeyConfig(
        keyCode: 0, // kVK_ANSI_A
        modifiers: 0x1000 | 0x0100 // controlKey | cmdKey
    )

    var displayString: String {
        var parts = ""
        if modifiers & 0x1000 != 0 { parts += "⌃" } // controlKey
        if modifiers & 0x0800 != 0 { parts += "⌥" } // optionKey
        if modifiers & 0x0200 != 0 { parts += "⇧" } // shiftKey
        if modifiers & 0x0100 != 0 { parts += "⌘" } // cmdKey
        parts += HotkeyConfig.keyName(for: keyCode)
        return parts
    }

    static func keyName(for keyCode: UInt32) -> String {
        let map: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
            8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
            16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
            23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
            30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L",
            38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/",
            45: "N", 46: "M", 47: ".", 49: "Space", 50: "`",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
            98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"
        ]
        return map[keyCode] ?? "Key(\(keyCode))"
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mod: UInt32 = 0
        if flags.contains(.command) { mod |= UInt32(0x0100) } // cmdKey
        if flags.contains(.shift)   { mod |= UInt32(0x0200) } // shiftKey
        if flags.contains(.option)  { mod |= UInt32(0x0800) } // optionKey
        if flags.contains(.control) { mod |= UInt32(0x1000) } // controlKey
        return mod
    }
}

enum SoundOption: String, CaseIterable {
    case none = "none"
    case tink = "Tink"
    case pop = "Pop"
    case glass = "Glass"
    case bottle = "Bottle"
    case purr = "Purr"

    var displayName: String {
        switch self {
        case .none:   return L("关闭（静音）", "Off")
        case .tink:   return L("清脆（Tink）", "Tink")
        case .pop:    return L("轻点（Pop）", "Pop")
        case .glass:  return L("玻璃（Glass）", "Glass")
        case .bottle: return L("水滴（Bottle）", "Bottle")
        case .purr:   return L("柔和（Purr）", "Purr")
        }
    }
}

enum SoundSettings {
    private static let storageKey = "WeSnap.CaptureSoundOption"

    static var current: SoundOption {
        get {
            guard let raw = UserDefaults.standard.string(forKey: storageKey),
                  let opt = SoundOption(rawValue: raw) else {
                return .none // Default OFF (silent)
            }
            return opt
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: storageKey)
        }
    }

    static func playIfEnabled() {
        let opt = current
        guard opt != .none else { return }
        NSSound(named: NSSound.Name(opt.rawValue))?.play()
    }

    static func preview(_ option: SoundOption) {
        guard option != .none else { return }
        NSSound(named: NSSound.Name(option.rawValue))?.play()
    }
}

enum SaveSettings {
    private static let storageKey = "WeSnap.DefaultSaveDirectory"
    /// The app is sandboxed: a folder the user picked stays writable after a relaunch only
    /// through a security-scoped bookmark. ~/Downloads is covered by an entitlement.
    private static let bookmarkKey = "WeSnap.DefaultSaveDirectoryBookmark"

    /// NSHomeDirectory() is the sandbox container; this is the user's real home.
    static let realHome: String = {
        if let dir = getpwuid(getuid())?.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }()

    static var downloadsURL: URL { URL(fileURLWithPath: realHome + "/Downloads", isDirectory: true) }

    static var defaultDirectoryURL: URL {
        get {
            if let savedPath = UserDefaults.standard.string(forKey: storageKey), !savedPath.isEmpty {
                return URL(fileURLWithPath: savedPath, isDirectory: true)
            }
            return downloadsURL
        }
        set {
            UserDefaults.standard.set(newValue.path, forKey: storageKey)
            if let data = try? newValue.bookmarkData(options: .withSecurityScope) {
                UserDefaults.standard.set(data, forKey: bookmarkKey)
            } else {
                UserDefaults.standard.removeObject(forKey: bookmarkKey)
            }
        }
    }

    /// Runs `body` with write access to the save folder.
    static func withDirectoryAccess<T>(_ body: (URL) throws -> T) rethrows -> T {
        if let data = UserDefaults.standard.data(forKey: bookmarkKey) {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope,
                                  relativeTo: nil, bookmarkDataIsStale: &stale) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if stale { defaultDirectoryURL = url }
                return try body(url)
            }
        }
        return try body(defaultDirectoryURL)
    }

    static var displayPath: String {
        let path = defaultDirectoryURL.path
        if path == realHome { return "~" }
        if path.hasPrefix(realHome + "/") {
            return "~" + path.dropFirst(realHome.count)
        }
        return path
    }

    static func savePNG(_ image: NSImage, prefix: String = "Trio") throws -> URL {
        try withDirectoryAccess { try writePNG(image, prefix: prefix, to: $0) }
    }

    private static func writePNG(_ image: NSImage, prefix: String, to dir: URL) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let stamp = formatter.string(from: Date())

        var candidate = dir.appendingPathComponent("\(prefix)_\(stamp).png")
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(prefix)_\(stamp)_\(counter).png")
            counter += 1
        }

        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "WeSnap.Save", code: -1, userInfo: [NSLocalizedDescriptionKey: L("PNG 编码失败", "PNG encoding failed")])
        }

        try png.write(to: candidate, options: .atomic)
        return candidate
    }
}
