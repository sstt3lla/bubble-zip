import Foundation

public enum AppLanguage: String, CaseIterable, Codable, Sendable, Identifiable {
    case ru, en
    public var id: String { rawValue }
    /// Shown in its own language, so it can be found from the wrong one.
    public var title: String { self == .ru ? "Русский" : "English" }
    public var locale: Locale { Locale(identifier: rawValue) }

    public static var system: AppLanguage {
        (Locale.preferredLanguages.first ?? "en").hasPrefix("ru") ? .ru : .en
    }
}

/// The language of the app. English texts are the keys; the Russian ones are in
/// `ru.lproj/Localizable.strings`. Changing it needs no restart.
public enum Localizer {
    private static let key = "BZLanguage"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: (AppLanguage, Bundle)?

    public static var language: AppLanguage {
        get { current.0 }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            // System parts of the app (menus, dialogs) follow after the next launch.
            UserDefaults.standard.set([newValue.rawValue], forKey: "AppleLanguages")
            lock.withLock { cached = nil }
        }
    }

    private static var current: (AppLanguage, Bundle) {
        lock.withLock {
            if let cached { return cached }
            let l = UserDefaults.standard.string(forKey: key).flatMap(AppLanguage.init(rawValue:)) ?? .system
            let b = Bundle.main.path(forResource: l.rawValue, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
            cached = (l, b)
            return (l, b)
        }
    }

    static var bundle: Bundle { current.1 }
}

/// The text in the app’s language.
public func L(_ text: String.LocalizationValue) -> String {
    String(localized: text, bundle: Localizer.bundle, locale: Localizer.language.locale)
}

/// The same for a text that is not a literal (a name kept in a table).
public func LKey(_ text: String) -> String {
    Localizer.bundle.localizedString(forKey: text, value: text, table: nil)
}
