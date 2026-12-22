import Foundation

/// An installed app as the Apps screen sees it.
public struct AppTarget: Hashable, Identifiable, Sendable {
    /// Path of the `.app` bundle.
    public var path: String
    public var name: String
    /// Name of the main executable, the way older rules match it.
    public var executable: String

    public var id: String { path }

    public init(path: String, name: String, executable: String) {
        self.path = path; self.name = name; self.executable = executable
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

    /// The programs whose connections stand for the app when we ask where it goes.
    var programs: [(path: String, name: String)] {
        if isSafari {
            return [("/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.Networking.xpc/Contents/MacOS/com.apple.WebKit.Networking",
                     "com.apple.WebKit.Networking")]
        }
        return [("\(path)/Contents/MacOS/\(executable)", executable),
                ("\(path)/Contents/Frameworks/\(executable) Helper.app/Contents/MacOS/\(executable) Helper", "\(executable) Helper")]
    }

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

extension RuleSet {
    /// The set behind the Apps and Websites lists. It is always checked first.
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

    /// Where the app's connections go now. Website rules can still send single sites elsewhere.
    public func route(for app: AppTarget) -> RouteTarget { route(for: app, in: orderedRuleSets) }

    private func route(for app: AppTarget, in sets: [RuleSet]) -> RouteTarget {
        for set in sets where set.isEnabled && set.remote == nil {
            for rule in set.rules where rule.isEnabled && rule.kind == .app && rule.sites.isEmpty {
                if rule.values.contains(where: { value in app.programs.contains { Self.matches(value, $0) } }) { return rule.route }
            }
        }
        return defaultRoute
    }

    private static func matches(_ value: String, _ program: (path: String, name: String)) -> Bool {
        if value.hasPrefix("^") { return program.path.range(of: value, options: .regularExpression) != nil }
        if value.hasPrefix("/") { return program.path == value }
        return program.name == value
    }

    /// Sends an app somewhere. A choice equal to what the other rules say is not kept.
    public mutating func setRoute(_ route: RouteTarget, for app: AppTarget) {
        var rules = choices.filter { !($0.kind == .app && $0.values == app.ruleValues) }
        if self.route(for: app, in: ruleSets.filter { !$0.isChoices }) != route {
            rules.append(Rule(name: app.name, kind: .app, values: app.ruleValues, route: route))
        }
        store(rules)
    }

    /// Websites chosen by the user, in the order they were added.
    public var chosenSites: [Rule] { choices.filter { $0.kind == .website } }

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
