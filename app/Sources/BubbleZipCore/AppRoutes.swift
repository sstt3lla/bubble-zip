import Foundation

/// An installed app the user can give a route of its own.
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
        if isSafari {
            return [Self.webKitPattern, #"^/(System/Cryptexes/App/System/)?Applications/Safari\.app/"#]
        }
        return ["^" + Self.escape(path) + "/"]
    }

    static let webKitPattern = #"^/System/.*/com\.apple\.WebKit\.Networking$"#

    /// Escapes for a regular expression both Go (sing-box) and Foundation read alike.
    static func escape(_ s: String) -> String {
        s.reduce(into: "") { out, c in
            if #"\.+*?()|[]{}^$"#.contains(c) { out.append("\\") }
            out.append(c)
        }
    }

    /// The `.app` bundle a rule value made from `ruleValues` stands for, to show its icon.
    public static func path(ofValue v: String) -> String? {
        if v == webKitPattern { return "/Applications/Safari.app" }
        guard v.hasPrefix("^/"), v.hasSuffix(".app/") else { return nil }
        return String(v.dropFirst().dropLast()).replacingOccurrences(of: "\\", with: "")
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

extension RuleSet {
    /// The set behind the “Apps and Websites” list. It is always checked first.
    public static let choicesID = UUID(uuidString: "B0BB1E00-0000-4000-8000-000000000001")!
    public var isChoices: Bool { id == Self.choicesID }
}

extension RoutingSettings {
    /// Rule sets in the order they are checked: the user's per-app choices first.
    public var orderedRuleSets: [RuleSet] {
        ruleSets.filter(\.isChoices) + ruleSets.filter { !$0.isChoices }
    }

    /// Rule sets the user manages by hand.
    public var visibleRuleSets: [RuleSet] { ruleSets.filter { !$0.isChoices } }

    public var choices: [Rule] { ruleSets.first(where: \.isChoices)?.rules ?? [] }

    /// The user's own choice for an app, nil when it follows the other rules.
    public func chosenRoute(for app: AppTarget) -> RouteTarget? {
        choices.first { $0.kind == .app && $0.values == app.ruleValues }?.route
    }

    /// Sends an app somewhere, whatever the other rules say, until the choice is removed.
    public mutating func setRoute(_ route: RouteTarget, for app: AppTarget) {
        var rules = choices
        if let i = rules.firstIndex(where: { $0.kind == .app && $0.values == app.ruleValues }) {
            rules[i].route = route
        } else {
            rules.append(Rule(name: app.name, kind: .app, values: app.ruleValues, route: route))
        }
        store(rules)
    }

    public mutating func setRoute(_ route: RouteTarget, forChoice id: UUID) {
        store(choices.map { rule in
            var rule = rule
            if rule.id == id { rule.route = route }
            return rule
        })
    }

    /// Adds a site or changes its route. False when the text is not a site address.
    @discardableResult
    public mutating func setRoute(_ route: RouteTarget, forSite raw: String) -> Bool {
        guard let site = Self.siteName(raw) else { return false }
        var rules = choices
        if let i = rules.firstIndex(where: { $0.kind == .website && $0.values == [site] }) {
            rules[i].route = route
        } else {
            rules.append(Rule(name: site, kind: .website, values: [site], route: route))
        }
        store(rules)
        return true
    }

    public mutating func removeChoice(_ id: UUID) { store(choices.filter { $0.id != id }) }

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

    /// Sites go before apps, so "this site through the VPN" works in every browser.
    private mutating func store(_ rules: [Rule]) {
        let sorted = rules.filter { $0.kind != .app } + rules.filter { $0.kind == .app }
        ruleSets.removeAll(where: \.isChoices)
        if !sorted.isEmpty { ruleSets.insert(RuleSet(id: RuleSet.choicesID, name: "My Choices", rules: sorted), at: 0) }
    }
}
