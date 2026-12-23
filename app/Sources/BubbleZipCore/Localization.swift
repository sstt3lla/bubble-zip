import Foundation

public enum AppLanguage: String, CaseIterable, Codable, Sendable, Identifiable {
    case ru, en
    public var id: String { rawValue }
    /// Shown in its own language, so it can be found from the wrong one.
    public var title: String { self == .ru ? "Русский" : "English" }
    public var locale: Locale { Locale(identifier: rawValue) }

    public static var system: AppLanguage {
        // The Mac's own list: the app's copy of it is overridden by an earlier choice.
        let mac = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String]
        return ((mac ?? Locale.preferredLanguages).first ?? "en").hasPrefix("ru") ? .ru : .en
    }
}

/// The language of the app. English texts are the keys; the Russian ones are in
/// `ru.lproj/Localizable.strings`. Changing it needs no restart.
public enum Localizer {
    private static let key = "BZLanguage"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: (AppLanguage, Bundle)?

    /// The language in use.
    public static var language: AppLanguage { current.0 }

    /// The language the user chose; nil follows the Mac.
    public static var choice: AppLanguage? {
        get { UserDefaults.standard.string(forKey: key).flatMap(AppLanguage.init(rawValue:)) }
        set {
            // System parts of the app (menus, dialogs) follow after the next launch.
            if let newValue {
                UserDefaults.standard.set(newValue.rawValue, forKey: key)
                UserDefaults.standard.set([newValue.rawValue], forKey: "AppleLanguages")
            } else {
                UserDefaults.standard.removeObject(forKey: key)
                UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            }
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

/// A text of the interface with its inserted values. Every `\(…)` is `%@` in the pattern,
/// so the patterns can be read from the sources and checked against the dictionary.
public struct LText: ExpressibleByStringInterpolation, Sendable {
    public let pattern: String
    public let values: [String]

    public init(stringLiteral value: String) { pattern = value; values = [] }
    public init(stringInterpolation i: Interpolation) { pattern = i.pattern; values = i.values }

    public struct Interpolation: StringInterpolationProtocol {
        var pattern = ""
        var values: [String] = []
        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ literal: String) { pattern += literal }
        public mutating func appendInterpolation<T>(_ value: T) {
            pattern += "%@"
            values.append(String(describing: value))
        }
    }

    /// Puts the values into a template: `%@` in order, `%1$@` by number. Nothing else is
    /// special, so a percent sign in a text is safe.
    static func fill(_ template: String, _ values: [String]) -> String {
        guard !values.isEmpty else { return template }
        var out = "", rest = Substring(template), next = 0
        while let i = rest.firstIndex(of: "%") {
            out += rest[..<i]
            let tail = rest[i...]
            if tail.hasPrefix("%@") {
                if next < values.count { out += values[next] }
                next += 1
                rest = tail.dropFirst(2)
            } else if let n = tail.dropFirst().first?.wholeNumberValue, tail.dropFirst(2).hasPrefix("$@"),
                      (1...values.count).contains(n) {
                out += values[n - 1]
                rest = tail.dropFirst(4)
            } else {
                out += "%"
                rest = tail.dropFirst()
            }
        }
        return out + rest
    }
}

/// The text in the app’s language.
public func L(_ text: LText) -> String { LText.fill(LKey(text.pattern), text.values) }

/// The same for a text that is not a literal (a name kept in a table).
public func LKey(_ text: String) -> String {
    Localizer.bundle.localizedString(forKey: text, value: text, table: nil)
}
