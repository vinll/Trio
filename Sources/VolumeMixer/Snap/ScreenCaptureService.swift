import AppKit
import CoreGraphics
import CoreImage
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case permissionDenied
    case noDisplayFound
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return L("需要「录屏与系统录音」权限才能截屏。", "Screen Recording permission is needed to take screenshots.")
        case .noDisplayFound:
            return L("未找到可用的显示器。", "No display found.")
        case .captureFailed(let reason):
            return L("截屏失败：\(reason)", "Screenshot failed: \(reason)")
        }
    }
}

struct DisplayCaptureResult {
    let screen: NSScreen
    let image: CGImage
    let detectedWindows: [DetectedWindow]
}

/// Shared Metal-backed CIContext pre-warmed off the main thread so overlay creation is instant
enum SharedImageResources {
    static let ciContext: CIContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .cacheIntermediates: false
    ])

    static func warmUp() {
        DispatchQueue.global(qos: .utility).async {
            _ = ciContext
        }
    }
}

@MainActor
final class ScreenCaptureService {
    static let shared = ScreenCaptureService()

    private struct CachedShareableDisplays {
        let displaysByID: [CGDirectDisplayID: SCDisplay]
        let ownApp: SCRunningApplication?
        let updatedAt: Date
    }

    private var cachedContent: CachedShareableDisplays?
    private var keepWarmTimer: Timer?
    private var isWarmingUp = false
    private var isScreenAsleep = false
    private var hasConfirmedPermission = false
    private var lastWarmupTime: CFAbsoluteTime = 0
    private var screenChangeDebounceTask: Task<Void, Never>?
    private let logQueue = DispatchQueue(label: "com.vin.wesnap.perflog", qos: .utility)

    private init() {}

    nonisolated func hasScreenCapturePermission() -> Bool {
        return CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    nonisolated func requestPermissionIfNeeded() -> Bool {
        if CGPreflightScreenCaptureAccess() {
            return true
        }
        return CGRequestScreenCaptureAccess()
    }

    /// Starts background pre-warming of Metal CIContext & replayd capture pipeline (only when authorized & display awake)
    func startKeepWarm() {
        SharedImageResources.warmUp()

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                ScreenCaptureService.shared.invalidateCache()
                OverlayWindowPool.shared.pruneDisconnectedScreens()
                ScreenCaptureService.shared.scheduleDebouncedWarmup(delaySeconds: 1.5)
            }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                ScreenCaptureService.shared.isScreenAsleep = true
            }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                ScreenCaptureService.shared.isScreenAsleep = false
                try? await Task.sleep(nanoseconds: 800_000_000)
                ScreenCaptureService.shared.warmUpIfAuthorized()
            }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                ScreenCaptureService.shared.isScreenAsleep = false
                ScreenCaptureService.shared.invalidateCache()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                ScreenCaptureService.shared.warmUpIfAuthorized()
            }
        }

        // Initial launch warm-up (spawns & warms replayd immediately so first capture is instant)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            ScreenCaptureService.shared.warmUpIfAuthorized()
        }

        // Every 4 minutes while screen is awake, send a tiny 16x16 capture pulse so macOS launchd never kills idle replayd
        keepWarmTimer?.invalidate()
        keepWarmTimer = Timer.scheduledTimer(withTimeInterval: 240, repeats: true) { _ in
            Task { @MainActor in
                ScreenCaptureService.shared.warmUpIfAuthorized()
            }
        }
        keepWarmTimer?.tolerance = 20
    }

    func invalidateCache() {
        cachedContent = nil
    }

    func scheduleDebouncedWarmup(delaySeconds: Double) {
        screenChangeDebounceTask?.cancel()
        screenChangeDebounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            warmUpIfAuthorized(force: true)
        }
    }

    func warmUpIfAuthorized(force: Bool = false) {
        let authorized = hasConfirmedPermission || CGPreflightScreenCaptureAccess()
        let now = CFAbsoluteTimeGetCurrent()
        guard !isWarmingUp, !isScreenAsleep, authorized else { return }
        if !force && (now - lastWarmupTime) < 30.0 { return }
        isWarmingUp = true
        lastWarmupTime = now
        Task {
            let t0 = CFAbsoluteTimeGetCurrent()
            do {
                let cache = try await self.refreshShareableContent()
                self.hasConfirmedPermission = true
                // Perform a tiny 16x16 one-shot screenshot pulse to keep replayd's capture pipeline genuinely hot in RAM
                if let primaryDisplay = cache.displaysByID[CGMainDisplayID()] ?? cache.displaysByID.values.first {
                    let filter = SCContentFilter(display: primaryDisplay, excludingWindows: [])
                    if #available(macOS 26.0, *) {
                        let config = SCScreenshotConfiguration()
                        config.width = 16
                        config.height = 16
                        config.showsCursor = false
                        config.ignoreShadows = false
                        config.displayIntent = .local
                        config.dynamicRange = .sdr
                        _ = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: config)
                    } else {
                        let config = SCStreamConfiguration()
                        config.width = 16
                        config.height = 16
                        config.scalesToFit = true
                        config.showsCursor = false
                        config.capturesAudio = false
                        config.ignoreShadowsDisplay = false
                        config.captureResolution = .nominal
                        _ = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    }
                }
                let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                self.appendPerfLog(String(format: "warmup ok total=%.1fms", ms))
            } catch {
                self.appendPerfLog("warmup skipped/err: \(error.localizedDescription)")
            }
            await MainActor.run {
                self.isWarmingUp = false
            }
        }
    }

    private func refreshShareableContent() async throws -> CachedShareableDisplays {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        } catch {
            throw CaptureError.permissionDenied
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApp = content.applications.first(where: { $0.processID == ownPID })
        var map: [CGDirectDisplayID: SCDisplay] = [:]
        for d in content.displays {
            map[d.displayID] = d
        }
        let cached = CachedShareableDisplays(displaysByID: map, ownApp: ownApp, updatedAt: Date())
        self.cachedContent = cached
        return cached
    }

    /// Captures ALL connected displays in parallel, reusing warm cached SCDisplay handles & hot replayd pipeline
    func captureAllDisplays() async throws -> [DisplayCaptureResult] {
        let tStart = CFAbsoluteTimeGetCurrent()
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            throw CaptureError.noDisplayFound
        }

        // Snapshot visible windows in front-to-back z-order before showing any overlay
        let rawWindowList = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        let tWin = CFAbsoluteTimeGetCurrent()
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height

        let neededIDs = screens.compactMap { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }
        let usableCache: CachedShareableDisplays?
        if let cache = cachedContent, neededIDs.allSatisfy({ cache.displaysByID[$0] != nil }) {
            usableCache = cache
        } else {
            usableCache = nil
        }

        if let cache = usableCache {
            do {
                let results = try await performParallelCapture(
                    screens: screens,
                    cache: cache,
                    rawWindowList: rawWindowList,
                    primaryHeight: primaryHeight
                )
                hasConfirmedPermission = true
                let tEnd = CFAbsoluteTimeGetCurrent()
                appendPerfLog(String(
                    format: "capture cacheHit=true screens=%d win=%.1fms frame=%.1fms total=%.1fms",
                    results.count,
                    (tWin - tStart) * 1000,
                    (tEnd - tWin) * 1000,
                    (tEnd - tStart) * 1000
                ))
                return results
            } catch {
                cachedContent = nil
            }
        }

        let tRefStart = CFAbsoluteTimeGetCurrent()
        let freshCache = try await refreshShareableContent()
        let tRefEnd = CFAbsoluteTimeGetCurrent()
        let results = try await performParallelCapture(
            screens: screens,
            cache: freshCache,
            rawWindowList: rawWindowList,
            primaryHeight: primaryHeight
        )
        hasConfirmedPermission = true
        let tEnd = CFAbsoluteTimeGetCurrent()
        appendPerfLog(String(
            format: "capture cacheHit=false screens=%d win=%.1fms scContent=%.1fms frame=%.1fms total=%.1fms",
            results.count,
            (tWin - tStart) * 1000,
            (tRefEnd - tRefStart) * 1000,
            (tEnd - tRefEnd) * 1000,
            (tEnd - tStart) * 1000
        ))
        return results
    }

    private func performParallelCapture(
        screens: [NSScreen],
        cache: CachedShareableDisplays,
        rawWindowList: [[String: Any]],
        primaryHeight: CGFloat
    ) async throws -> [DisplayCaptureResult] {
        struct ScreenCaptureTask {
            let index: Int
            let screen: NSScreen
            let scDisplay: SCDisplay
            let windows: [DetectedWindow]
            let pixelWidth: Int
            let pixelHeight: Int
        }

        var tasks: [ScreenCaptureTask] = []
        for (index, screen) in screens.enumerated() {
            guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  let scDisplay = cache.displaysByID[displayID] else {
                continue
            }
            let windows = detectWindows(on: screen, rawList: rawWindowList, primaryHeight: primaryHeight)
            let scale = screen.backingScaleFactor
            tasks.append(ScreenCaptureTask(
                index: index,
                screen: screen,
                scDisplay: scDisplay,
                windows: windows,
                pixelWidth: Int(screen.frame.width * scale),
                pixelHeight: Int(screen.frame.height * scale)
            ))
        }

        guard !tasks.isEmpty else {
            throw CaptureError.noDisplayFound
        }

        var results: [(Int, DisplayCaptureResult)] = []
        try await withThrowingTaskGroup(of: (Int, CGImage).self) { group in
            for task in tasks {
                // IMPORTANT: Use `excludingWindows: []` (NOT `excludingApplications`) so WindowServer
                // captures the true hardware-composited display surface with full window drop shadows,
                // 1px rim highlights, and Liquid Glass depth!
                let filter = SCContentFilter(display: task.scDisplay, excludingWindows: [])
                let pixelW = task.pixelWidth
                let pixelH = task.pixelHeight
                let idx = task.index

                group.addTask(priority: .userInitiated) {
                    if #available(macOS 26.0, *) {
                        let config = SCScreenshotConfiguration()
                        config.width = pixelW
                        config.height = pixelH
                        config.showsCursor = false
                        config.ignoreShadows = false
                        config.ignoreClipping = false
                        config.includeChildWindows = true
                        config.displayIntent = .local
                        config.dynamicRange = .sdr
                        let output = try await SCScreenshotManager.captureScreenshot(
                            contentFilter: filter,
                            configuration: config
                        )
                        if let img = output.sdrImage {
                            return (idx, img)
                        }
                    }

                    let config = SCStreamConfiguration()
                    config.width = pixelW
                    config.height = pixelH
                    config.scalesToFit = false
                    config.showsCursor = false
                    config.capturesAudio = false
                    config.ignoreShadowsDisplay = false
                    config.ignoreGlobalClipDisplay = false
                    if #available(macOS 14.2, *) {
                        config.includeChildWindows = true
                    }
                    config.captureResolution = .best
                    let img = try await SCScreenshotManager.captureImage(
                        contentFilter: filter,
                        configuration: config
                    )
                    return (idx, img)
                }
            }

            for try await (idx, img) in group {
                if let matched = tasks.first(where: { $0.index == idx }) {
                    results.append((idx, DisplayCaptureResult(
                        screen: matched.screen,
                        image: img,
                        detectedWindows: matched.windows
                    )))
                }
            }
        }

        return results.sorted { $0.0 < $1.0 }.map { $0.1 }
    }

    func logPerf(_ message: String) {
        appendPerfLog(message)
    }

    private func appendPerfLog(_ message: String) {
        let ts = ISO8601DateFormatter().string(from: Date())
        let line = "[\(ts)] \(message)\n"
        logQueue.async {
            let logDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs", isDirectory: true)
            let logURL = logDir.appendingPathComponent("WeSnap.log")
            try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
            var existing = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
            existing.append(line)
            let lines = existing.split(separator: "\n", omittingEmptySubsequences: true)
            let trimmed = lines.suffix(80).joined(separator: "\n") + "\n"
            try? trimmed.write(to: logURL, atomically: true, encoding: .utf8)
        }
    }

    /// Enumerates visible normal app windows (layer == 0) on `screen` in exact front-to-back z-order
    func detectWindows(on screen: NSScreen, rawList: [[String: Any]], primaryHeight: CGFloat) -> [DetectedWindow] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let screenBounds = CGRect(origin: .zero, size: screen.frame.size)
        var results: [DetectedWindow] = []

        let ignoredOwners: Set<String> = [
            "Window Server",
            "Wallpaper",
            "Dock",
            "ControlCenter",
            "NotificationCenter",
            "Notification Center",
            "SystemUIServer",
            "universalAccessAuthWarn",
            "CoreServicesUIAgent",
            "Spotlight"
        ]

        for info in rawList {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID else {
                continue
            }
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else {
                continue
            }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.05 {
                continue
            }
            guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                continue
            }

            let ownerName = (info[kCGWindowOwnerName as String] as? String) ?? ""
            let windowTitle = (info[kCGWindowName as String] as? String) ?? ""

            if ownerName.isEmpty || ignoredOwners.contains(ownerName) {
                continue
            }
            if ownerName == "Finder" && windowTitle.isEmpty && cgRect.width >= screen.frame.width - 2 && cgRect.height >= screen.frame.height - 2 {
                continue
            }

            let globalNS = CGRect(
                x: cgRect.origin.x,
                y: primaryHeight - cgRect.origin.y - cgRect.height,
                width: cgRect.width,
                height: cgRect.height
            )

            let localRect = CGRect(
                x: globalNS.origin.x - screen.frame.origin.x,
                y: globalNS.origin.y - screen.frame.origin.y,
                width: globalNS.width,
                height: globalNS.height
            ).intersection(screenBounds)

            guard !localRect.isNull, localRect.width >= 30, localRect.height >= 30 else {
                continue
            }

            let windowID = (info[kCGWindowNumber as String] as? CGWindowID) ?? 0
            results.append(DetectedWindow(
                windowID: windowID,
                ownerName: ownerName,
                title: windowTitle,
                localRect: localRect.integral
            ))
        }

        return results
    }
}
