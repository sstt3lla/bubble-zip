import Foundation
import Testing
@testable import BubbleZipCore

@Suite struct AppRoutesTests {
    let telegram = AppTarget(path: "/Applications/Telegram.app", name: "Telegram")
    let safari = AppTarget(path: "/Applications/Safari.app", name: "Safari")

    @Test func everythingFollowsTheDefault() {
        let r = RoutingSettings()
        #expect(r.route(for: telegram) == .proxy)
        #expect(r.route(for: safari) == .proxy)
    }

    /// Also when it says the same as the default: the default can change later.
    @Test func aChoiceStaysUntilItIsRemoved() {
        var r = RoutingSettings()
        r.setRoute(.direct, for: telegram)
        #expect(r.route(for: telegram) == .direct)
        #expect(r.route(for: safari) == .proxy)
        r.setRoute(.proxy, forChoice: r.choices[0].id)
        #expect(r.chosenRoute(for: telegram) == .proxy)
        r.defaultRoute = .vpn
        #expect(r.route(for: telegram) == .proxy)
        r.setRoute(.block, for: telegram)
        #expect(r.choices.map(\.route) == [.block])
        r.removeChoice(r.choices[0].id)
        #expect(r.ruleSets.isEmpty)
        #expect(r.route(for: telegram) == .vpn)
    }

    @Test func theAppBehindAChoiceIsFound() {
        for path in ["/Applications/A.B (1).app", "/Applications/Safari.app"] {
            #expect(AppTarget.path(ofValue: AppTarget(path: path, name: "").ruleValues[0]) == path)
        }
        #expect(AppTarget.path(ofValue: "Telegram") == nil)
        #expect(AppTarget.path(ofValue: "^/Applications/(A|B)/") == nil)
    }

    @Test func choiceBeatsOlderRulesEvenWhenSetsMove() {
        var r = RoutingSettings(ruleSets: [RuleSet(name: "Work", rules: [Rule(name: "TG", kind: .app, values: ["Telegram"], route: .vpn)])])
        #expect(r.route(for: telegram) == .vpn)
        r.setRoute(.proxy, for: telegram)
        r.ruleSets.reverse()
        #expect(r.route(for: telegram) == .proxy)
        #expect(r.orderedRuleSets.first?.isChoices == true)
        #expect(r.visibleRuleSets.map(\.name) == ["Work"])
    }

    @Test func safariMatchesTheSystemNetworkProcess() {
        var r = RoutingSettings()
        r.setRoute(.vpn, for: safari)
        #expect(r.route(for: safari) == .vpn)
        #expect(r.chosenRoute(for: safari) == .vpn)
    }

    @Test func dotsInPathsAreNotWildcards() {
        var r = RoutingSettings()
        r.setRoute(.direct, for: AppTarget(path: "/Applications/A.B (1).app", name: "A.B"))
        #expect(r.route(for: AppTarget(path: "/Applications/AxB (1).app", name: "")) == .proxy)
        #expect(r.route(for: AppTarget(path: "/Applications/A.B (1).app", name: "")) == .direct)
        #expect(AppTarget.displayName(ofValue: r.choices[0].values[0]) == "A.B (1)")
    }

    @Test func sites() {
        #expect(RoutingSettings.siteName("https://www.Example.com/a?b") == "example.com")
        #expect(RoutingSettings.siteName("example.com:8080") == "example.com")
        #expect(RoutingSettings.siteName("hello") == nil)
        #expect(RoutingSettings.siteName("10.0.0.1") == nil)
        #expect(RoutingSettings.siteName("пример.рф") == "xn--e1afmkfd.xn--p1ai")
        var r = RoutingSettings()
        r.setRoute(.direct, for: telegram)
        let set1 = r.setRoute(.vpn, forSite: "example.com")
        #expect(set1)
        let set2 = r.setRoute(.block, forSite: "https://example.com/")
        #expect(set2)
        #expect(r.sites.map(\.route) == [.block])
        #expect(r.choices.first?.kind == .website)
        r.removeChoice(r.sites[0].id)
        #expect(r.sites.isEmpty)
    }

    @Test func oldDirectRulesMoveOnce() {
        var d = AppData()
        d.proxies = [ProxyConnection(name: "P", host: "h", port: 1)]
        d.settings.directRulesMovedToProxy = nil
        d.routing.ruleSets = [RuleSet(name: "Old", rules: [Rule(name: "a", kind: .app, values: ["a"], route: .direct)])]
        d.moveDirectRulesToProxy()
        #expect(d.routing.ruleSets[0].rules[0].route == .proxy)
        d.routing.ruleSets[0].rules[0].route = .direct
        d.moveDirectRulesToProxy()
        #expect(d.routing.ruleSets[0].rules[0].route == .direct)
    }
}

private extension AppTarget {
    private var executable: String { URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent }

    /// The programs whose connections stand for the app when we ask where it goes.
    var programs: [(path: String, name: String)] {
        if isSafari {
            return [("/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.Networking.xpc/Contents/MacOS/com.apple.WebKit.Networking",
                     "com.apple.WebKit.Networking")]
        }
        return [("\(path)/Contents/MacOS/\(executable)", executable),
                ("\(path)/Contents/Frameworks/\(executable) Helper.app/Contents/MacOS/\(executable) Helper", "\(executable) Helper")]
    }
}

private extension RoutingSettings {
    var sites: [Rule] { choices.filter { $0.kind == .website } }

    /// Where the app's connections go now. Website rules can still send single sites elsewhere.
    func route(for app: AppTarget) -> RouteTarget { route(for: app, in: orderedRuleSets) }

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
}
