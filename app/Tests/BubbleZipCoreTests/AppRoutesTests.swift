import Foundation
import Testing
@testable import BubbleZipCore

@Suite struct AppRoutesTests {
    let telegram = AppTarget(path: "/Applications/Telegram.app", name: "Telegram", executable: "Telegram")
    let safari = AppTarget(path: "/Applications/Safari.app", name: "Safari", executable: "Safari")

    @Test func everythingFollowsTheDefault() {
        let r = RoutingSettings()
        #expect(r.route(for: telegram) == .proxy)
        #expect(r.route(for: safari) == .proxy)
    }

    @Test func choiceIsKeptOnlyWhenItDiffers() {
        var r = RoutingSettings()
        r.setRoute(.direct, for: telegram)
        #expect(r.route(for: telegram) == .direct)
        #expect(r.route(for: safari) == .proxy)
        r.setRoute(.proxy, for: telegram)
        #expect(r.ruleSets.isEmpty)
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
        r.setRoute(.direct, for: AppTarget(path: "/Applications/A.B (1).app", name: "A.B", executable: "x"))
        #expect(r.route(for: AppTarget(path: "/Applications/AxB (1).app", name: "", executable: "x")) == .proxy)
        #expect(r.route(for: AppTarget(path: "/Applications/A.B (1).app", name: "", executable: "x")) == .direct)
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
        #expect(r.chosenSites.map(\.route) == [.block])
        #expect(r.choices.first?.kind == .website)
        r.removeChoice(r.chosenSites[0].id)
        #expect(r.chosenSites.isEmpty)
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
