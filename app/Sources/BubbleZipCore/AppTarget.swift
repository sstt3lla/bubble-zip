import Foundation

/// An installed app the user can add to a rule.
public struct AppTarget: Hashable, Identifiable, Sendable {
    /// Path of the `.app` bundle.
    public var path: String
    public var name: String

    public var id: String { path }

    public init(path: String, name: String) {
        self.path = path; self.name = name
    }

    public var isSafari: Bool { path.hasSuffix("/Safari.app") }

    /// What a rule for this app matches: every program inside the bundle. Safari
    /// loads pages in a system process outside its bundle, so that one is added.
    public var ruleValues: [String] {
        if isSafari { return Self.safariPatterns }
        return ["^" + Self.escape(path) + "/"]
    }

    static let webKitPattern = #"^/System/.*/com\.apple\.WebKit\.Networking$"#
    static let safariPatterns = [webKitPattern, #"^/(System/Cryptexes/App/System/)?Applications/Safari\.app/"#]

    /// Escapes for a regular expression both Go (sing-box) and Foundation read alike.
    static func escape(_ s: String) -> String {
        s.reduce(into: "") { out, c in
            if #"\.+*?()|[]{}^$"#.contains(c) { out.append("\\") }
            out.append(c)
        }
    }

    /// Readable name of an app rule value: `^/Applications/Foo\.app/` is "Foo".
    public static func displayName(ofValue v: String) -> String {
        if v == webKitPattern { return "Safari (com.apple.WebKit.Networking)" }
        guard v.hasPrefix("^") || v.hasPrefix("/") else { return v }
        let plain = v.hasPrefix("^") ? String(v.dropFirst()).replacingOccurrences(of: "\\", with: "") : v
        if let app = plain.split(separator: "/").last(where: { $0.hasSuffix(".app") }) { return String(app.dropLast(4)) }
        return (plain as NSString).lastPathComponent
    }
}

extension Rule {
    /// Group and site-specific rules belong in the full editor. Safari alone uses two patterns.
    public var isSingleAppRoute: Bool {
        isEnabled && kind == .app && sites.isEmpty && route != .block &&
            (values.count == 1 || values == AppTarget.safariPatterns)
    }
}

extension AppData {
    /// Versions 2.5.0–2.6.2 kept the routes of single apps and sites in a hidden set that was
    /// always checked first. It becomes an ordinary one at the top: the routes stay the same.
    public mutating func showHiddenChoices() {
        let hidden = UUID(uuidString: "B0BB1E00-0000-4000-8000-000000000001")!
        guard let i = routing.ruleSets.firstIndex(where: { $0.id == hidden }) else { return }
        var set = routing.ruleSets.remove(at: i)
        set.id = UUID()
        routing.ruleSets.insert(set, at: 0)
    }
}

extension RuleValidation {
    /// "https://www.Example.com/page" becomes "example.com".
    public static func siteName(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        if let end = s.firstIndex(where: { "/?#".contains($0) }) { s = String(s[..<end]) }
        if let at = s.lastIndex(of: "@") { s = String(s[s.index(after: at)...]) }
        if let colon = s.firstIndex(of: ":") { s = String(s[..<colon]) }
        if s.hasPrefix("www.") { s = String(s.dropFirst(4)) }
        if s.hasSuffix(".") { s = String(s.dropLast()) }
        // Names in other alphabets travel as punycode, and URL knows how to write it.
        if s.contains(where: { !$0.isASCII }) { s = URLComponents(string: "https://\(s)")?.encodedHost?.lowercased() ?? s }
        let isAddress = s.range(of: #"^[0-9.]+$"#, options: .regularExpression) != nil
        return !isAddress && !s.contains("*") && RuleValidation.isValid(s, kind: .website) ? s : nil
    }
}
