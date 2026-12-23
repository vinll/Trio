import AppKit
import ServiceManagement

enum PanelTab: String { case monitor, volume }

/// App-wide preferences that don't belong to one feature.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    /// The popup always opens on the volume page.
    @Published var tab = PanelTab.volume
    @Published var language = AppLanguage.selected {
        didSet {
            AppLanguage.selected = language
            languageDidChange?()
        }
    }
    var languageDidChange: (() -> Void)?
    /// Readings shown as text next to the menu bar icon.
    @Published var menuBarMetrics = Set((UserDefaults.standard.stringArray(forKey: "menuBar.metrics") ?? []).compactMap(Metric.init)) {
        didSet { UserDefaults.standard.set(menuBarMetrics.map(\.rawValue), forKey: "menuBar.metrics") }
    }

    @Published private(set) var launchAtLogin = false
    @Published private(set) var loginItemNote: String?

    func refreshLoginItemStatus() {
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled || status == .requiresApproval
        loginItemNote = status == .requiresApproval ? L("需要在“系统设置 → 通用 → 登录项”中允许", "Allow it in System Settings → General → Login Items") : nil
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            refreshLoginItemStatus()
        } catch {
            NSLog("Trio: login item change failed: \(error)")
            refreshLoginItemStatus()
            loginItemNote = L("设置失败：\(error.localizedDescription)", "Couldn't change this: \(error.localizedDescription)")
        }
    }
}
