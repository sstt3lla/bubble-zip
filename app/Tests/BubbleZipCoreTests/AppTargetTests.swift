import Foundation
import Testing
@testable import BubbleZipCore

@Suite struct AppTargetTests {
    let telegram = AppTarget(path: "/Applications/Telegram.app", name: "Telegram")

    private func matches(_ app: AppTarget, _ program: String) -> Bool {
        app.ruleValues.contains { program.range(of: $0, options: .regularExpression) != nil }
    }

    @Test func aRuleCoversEveryProgramInsideTheApp() {
        #expect(matches(telegram, "/Applications/Telegram.app/Contents/MacOS/Telegram"))
        #expect(matches(telegram, "/Applications/Telegram.app/Contents/Frameworks/X Helper.app/Contents/MacOS/X Helper"))
        #expect(!matches(telegram, "/Applications/Telegram.app.old/Contents/MacOS/Telegram"))
    }

    @Test func safariMatchesTheSystemNetworkProcess() {
        let safari = AppTarget(path: "/Applications/Safari.app", name: "Safari")
        #expect(matches(safari, "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.Networking.xpc/Contents/MacOS/com.apple.WebKit.Networking"))
        #expect(matches(safari, "/System/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari"))
    }

    @Test func dotsInPathsAreNotWildcards() {
        let app = AppTarget(path: "/Applications/A.B (1).app", name: "A.B")
        #expect(matches(app, "/Applications/A.B (1).app/Contents/MacOS/x"))
        #expect(!matches(app, "/Applications/AxB (1).app/Contents/MacOS/x"))
        #expect(AppTarget.displayName(ofValue: app.ruleValues[0]) == "A.B (1)")
    }

    /// sing-box joins process_name, process_path and process_path_regex with AND.
    @Test func namesPathsAndPickedAppsWorkInOneRule() throws {
        let rule = Rule(name: "r", kind: .app, values: ["codex", "/usr/bin/curl"] + telegram.ruleValues, route: .proxy)
        let item = try #require(KitExporter.kitRule(rule, comment: "r"))
        #expect(item["process_name"] == nil && item["process_path"] == nil)
        let patterns = item["process_path_regex"]?.stringArray ?? []
        func hit(_ path: String) -> Bool { patterns.contains { path.range(of: $0, options: .regularExpression) != nil } }
        #expect(hit("/opt/homebrew/bin/codex") && hit("/usr/bin/curl") && hit("/Applications/Telegram.app/Contents/MacOS/Telegram"))
        #expect(!hit("/opt/homebrew/bin/codex2") && !hit("/opt/bin/mycodex") && !hit("/opt/usr/bin/curl"))
        let names = KitExporter.kitRule(Rule(name: "r", kind: .app, values: ["codex", "gh"], route: .proxy), comment: "r")
        #expect(names?["process_name"]?.stringArray == ["codex", "gh"])
    }

    @Test func appShortcutsUseOrdinaryRules() throws {
        let secrets = MemorySecretStore()
        var d = try SampleData.make(secrets: secrets)
        d.mode = .split
        let before = d.routing.ruleSets
        let safari = AppTarget(path: "/Applications/Safari.app", name: "Safari")
        d.routing.routeApps([telegram, safari], via: .vpn, presetName: "Apps")
        let id = try #require(d.routing.appRouteSet?.rules.first { $0.name == "Telegram" }?.id)
        d.routing.routeApps([telegram], via: .direct, presetName: "Other")
        let restored = try JSONDecoder().decode(AppData.self, from: JSONEncoder().encode(d))
        #expect(restored.routing.appRouteSet?.rules.count == 2)
        #expect(restored.routing.appRouteSet?.rules.first { $0.id == id }?.route == .direct)
        #expect(Array(d.routing.ruleSets.dropFirst()) == before)
        #expect(d.routing.defaultRoute == .proxy)
        let explain = RouteExplainer(data: d)
        #expect(explain.explain(.init(process: "/Applications/Telegram.app/Contents/MacOS/Telegram")).route == "direct")
        #expect(explain.explain(.init(process: "/Applications/Safari.app/Contents/MacOS/Safari")).route == "vpn")
        #expect(explain.explain(.init(process: "/Applications/Other.app/Contents/MacOS/Other")).route == "proxy")
        d.routing.ruleSets[0].isEnabled = false
        d.routing.routeApps([telegram], via: .proxy, presetName: "Apps")
        #expect(d.routing.appRouteSet?.rules.first { $0.id == id }?.route == .direct)
        d.routing.ruleSets.removeFirst()
        #expect(d.routing.appRouteSet == nil)
    }

    @Test func missingConnectionCannotFallThroughToDirect() throws {
        for target in [RouteTarget.vpn, .proxy] {
            let secrets = MemorySecretStore()
            var d = try SampleData.make(secrets: secrets)
            d.mode = .split
            d.routing.defaultRoute = .direct
            let app = AppTarget(path: "/Applications/Chat.app", name: "Chat")
            d.routing.routeApps([app], via: target, presetName: "Apps")
            func match() throws -> JSONValue? {
                let c = try KitExporter(data: d, secrets: secrets).buildConfig(mode: .split, rulesDir: "/r", fileExists: { _ in true })
                return c["route"]?["rules"]?.arrayValue?.first { $0["process_path_regex"]?.stringArray == app.ruleValues }
            }
            let saved = (d.activeVPNID, d.activeProxyID)
            let tag = target == .vpn ? "vpn-auto" : "isp-main"
            #expect(try match()?["outbound"]?.stringValue == tag)
            if target == .vpn { d.activeVPNID = nil } else { d.activeProxyID = nil }
            #expect(try match()?["action"]?.stringValue == "reject")
            #expect(RouteExplainer(data: d).explain(.init(process: app.path + "/Contents/MacOS/Chat")).route == "block")
            (d.activeVPNID, d.activeProxyID) = saved
            #expect(try match()?["outbound"]?.stringValue == tag)
        }
    }

    @Test func appRoutesAndAutoWorkTogether() throws {
        let secrets = MemorySecretStore()
        var d = try SampleData.make(secrets: secrets)
        d.mode = .split
        d.routing = RoutingSettings() // No external rule databases needed.
        // Loopback fixtures are valid for sing-box check. The UI demo has dummy keys.
        let proxy = ProxyConnection(name: "Local", host: "127.0.0.1", port: 12000)
        d.proxies = [proxy]
        d.activeProxyID = proxy.id
        let i = try #require(d.subscriptions.firstIndex { $0.id == d.activeVPNID })
        var local: [String: JSONValue] = [:]
        for (index, server) in d.subscriptions[i].supportedServers.enumerated() {
            local[server.id] = ["type": "socks", "server": "127.0.0.1", "server_port": JSONValue(12001 + index)]
        }
        try secrets.set(d.subscriptions[i].outboundsSecretKey, String(decoding: try JSONValue.object(local).encoded(), as: UTF8.self))
        let excluded = try #require(d.subscriptions[i].supportedServers.first)
        let changed = d.subscriptions[i].setAutomatic(false, server: excluded)
        #expect(changed)
        let chat = AppTarget(path: "/Applications/Тест+ (Chat).app", name: "Chat")
        let browser = AppTarget(path: "/Applications/Safari.app", name: "Safari")
        let player = AppTarget(path: "/Applications/Player.app", name: "Player")
        d.routing.routeApps([chat], via: .vpn, presetName: "Apps")
        d.routing.routeApps([browser], via: .proxy, presetName: "Apps")
        d.routing.routeApps([player], via: .direct, presetName: "Apps")
        func config(_ name: String) throws -> JSONValue {
            let c = try KitExporter(data: d, secrets: secrets).buildConfig(mode: .split, rulesDir: "/r")
            if let dir = ProcessInfo.processInfo.environment["BZ_DUMP_CONFIGS"], !dir.isEmpty {
                try c.encoded().write(to: URL(fileURLWithPath: dir).appendingPathComponent("mac-apps-\(name).json"))
            }
            return c
        }
        func match(_ c: JSONValue, _ app: AppTarget) -> JSONValue? {
            c["route"]?["rules"]?.arrayValue?.first { $0["process_path_regex"]?.stringArray == app.ruleValues }
        }
        let c = try config("auto")
        func group(_ tag: String) -> [String]? {
            c["outbounds"]?.arrayValue?.first { $0["tag"]?.stringValue == tag }?["outbounds"]?.stringArray
        }
        #expect(group(KitExporter.vpnFastestTag)?.contains(excluded.id) == false)
        #expect(group(KitExporter.vpnTag)?.contains(excluded.id) == true)
        #expect(match(c, chat)?["outbound"]?.stringValue == KitExporter.vpnTag)
        #expect(match(c, browser)?["outbound"]?.stringValue == KitExporter.proxyTag)
        #expect(match(c, player)?["outbound"] == "direct")
        d.pause = .indefinite
        #expect(try match(config("paused"), browser)?["action"] == "reject")
        d.pause = nil
        d.activeVPNID = nil
        #expect(try match(config("missing"), chat)?["action"] == "reject")
    }

    @Test func pausedAppRouteMatchesTheGeneratedConfig() throws {
        let secrets = MemorySecretStore()
        var d = try SampleData.make(secrets: secrets)
        d.mode = .split
        d.routing.routeApps([telegram], via: .proxy, presetName: "Apps")
        d.pause = .indefinite
        let config = try KitExporter(data: d, secrets: secrets).buildConfig(mode: .split, rulesDir: "/r", fileExists: { _ in true })
        let match = config["route"]?["rules"]?.arrayValue?.first { $0["process_path_regex"]?.stringArray == telegram.ruleValues }
        #expect(match?["action"] == "reject")
        func explain(_ process: String = "/Applications/Telegram.app/Contents/MacOS/Telegram") -> String {
            RouteExplainer(data: d).explain(.init(process: process)).route
        }
        #expect(explain() == "block")
        #expect(explain("/Applications/Other.app/Contents/MacOS/Other") == "block")
        d.routing.routeApps([telegram], via: .vpn, presetName: "Apps")
        #expect(explain() == "vpn")
        d.routing.routeApps([telegram], via: .direct, presetName: "Apps")
        #expect(explain() == "direct")
        d.mode = .proxy
        #expect(explain() == "block")
        d.pause = nil
        #expect(explain() == "proxy")
    }

    @Test func quickAppEditingLeavesSiteAndGroupRulesAlone() throws {
        var routing = RoutingSettings()
        let safari = AppTarget(path: "/Applications/Safari.app", name: "Safari")
        routing.routeApps([telegram, safari], via: .vpn, presetName: "Apps")
        let i = try #require(routing.ruleSets[0].rules.firstIndex { $0.name == "Telegram" })
        routing.ruleSets[0].rules[i].sites = ["example.com"]
        routing.ruleSets[0].rules.append(Rule(name: "Group", kind: .app, values: telegram.ruleValues + ["helper"], route: .block))
        routing.ruleSets[0].rules.append(Rule(name: "Off", kind: .app, values: ["other"], route: .proxy, isEnabled: false))
        routing.routeApps([telegram], via: .direct, presetName: "Apps")
        let rules = try #require(routing.appRouteSet?.rules)
        #expect(rules.count == 5)
        #expect(rules.first { !$0.sites.isEmpty }?.route == .vpn)
        #expect(rules.filter(\.isSingleAppRoute).map(\.name) == ["Telegram", "Safari"])
    }

    @Test func aLinkBecomesTheNameOfItsSite() {
        #expect(RuleValidation.siteName("https://www.Example.com/a?b") == "example.com")
        #expect(RuleValidation.siteName("example.com:8080") == "example.com")
        #expect(RuleValidation.siteName("hello") == nil)
        #expect(RuleValidation.siteName("10.0.0.1") == nil)
        #expect(RuleValidation.siteName("geosite:openai") == nil)
        #expect(RuleValidation.siteName("пример.рф") == "xn--e1afmkfd.xn--p1ai")
    }

    /// The hidden set of 2.5.0–2.6.2 was checked first wherever it stood.
    @Test func hiddenChoicesBecomeAnOrdinarySetWithTheSameRoutes() throws {
        let secrets = MemorySecretStore()
        var d = try SampleData.make(secrets: secrets)
        let id = UUID(uuidString: "B0BB1E00-0000-4000-8000-000000000001")!
        let choices = RuleSet(id: id, name: "My Choices", rules: [
            Rule(name: "example.com", kind: .website, values: ["example.com"], route: .vpn),
            Rule(name: "Telegram", kind: .app, values: telegram.ruleValues, route: .direct),
        ])
        func config(_ d: AppData) throws -> Data {
            try KitExporter(data: d, secrets: secrets).buildConfig(mode: .split, rulesDir: "/r", fileExists: { _ in true }).encoded()
        }
        var first = d
        first.routing.ruleSets.insert(choices, at: 0)
        d.routing.ruleSets.append(choices)
        let others = d.routing.ruleSets.dropLast().map(\.id)
        d.showHiddenChoices()
        #expect(try config(d) == config(first))
        #expect(d.routing.ruleSets[0].rules == choices.rules)
        #expect(d.routing.ruleSets[0].id != id)
        #expect(d.routing.ruleSets.dropFirst().map(\.id) == others)
        // Moved down by the user, it stays there.
        d.routing.ruleSets.append(d.routing.ruleSets.removeFirst())
        let moved = d
        d.showHiddenChoices()
        #expect(d == moved)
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
