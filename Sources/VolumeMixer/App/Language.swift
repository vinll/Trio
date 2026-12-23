import Foundation

/// The interface language. Both texts sit next to each other in the code: `L("设置", "Settings")`.
enum AppLanguage: String, CaseIterable {
    case system, chinese = "zh", english = "en"

    private static let key = "app.language"

    static var selected = UserDefaults.standard.string(forKey: key).flatMap(AppLanguage.init) ?? .system {
        didSet {
            UserDefaults.standard.set(selected.rawValue, forKey: key)
            isChinese = resolve(selected)
        }
    }
    /// Set directly only by diagnostics, which must not change the saved choice.
    static var isChinese = resolve(selected)

    private static func resolve(_ language: AppLanguage) -> Bool {
        switch language {
        case .chinese: return true
        case .english: return false
        // Follows the system order, including a per-app choice made in System Settings.
        case .system: return Bundle.main.preferredLocalizations.first?.hasPrefix("zh")
            ?? (Locale.preferredLanguages.first?.hasPrefix("zh") == true)
        }
    }

    var title: String {
        switch self {
        case .system: return L("跟随系统", "System")
        case .chinese: return "简体中文"
        case .english: return "English"
        }
    }
}

func L(_ chinese: String, _ english: String) -> String { AppLanguage.isChinese ? chinese : english }
