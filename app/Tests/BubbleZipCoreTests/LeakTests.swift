import Foundation
import Testing
@testable import BubbleZipCore

/// 2.5.0: nothing on the Mac leaves with the real address unless a rule says so.
@Suite struct LeakTests {
    func sample() throws -> (AppData, MemorySecretStore) {
        let s = MemorySecretStore()
        return (try SampleData.make(secrets: s), s)
    }

    func build(_ d: AppData, _ s: SecretStore, _ mode: RoutingMode = .mixed) throws -> JSONValue {
        try KitExporter(data: d, secrets: s).buildConfig(mode: mode, rulesDir: "/tmp/r", fileExists: { _ in true })
    }

    func rules(_ c: JSONValue) -> [JSONValue] { c["route"]?["rules"]?.arrayValue ?? [] }
    func dns(_ c: JSONValue) -> [JSONValue] { c["dns"]?["rules"]?.arrayValue ?? [] }

    /// Writes the configs out for a real `sing-box check` when asked to.
    func dump(_ c: JSONValue, _ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["BZ_DUMP_CONFIGS"] else { return }
        try c.encoded().write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).json"))
    }

    @Test func pauseClosesTheProxyAndKeepsTheRest() throws {
        var (d, s) = try sample()
        d.pause = .indefinite
        let cfg = try build(d, s)
        try dump(cfg, "paused")
        #expect(cfg["route"]?["final"] == "blocked")
        #expect(!rules(cfg).contains { $0["outbound"] == "isp-main" })
        #expect(rules(cfg).contains { $0["outbound"] == "vpn-auto" && $0["inbound"] == nil })
        #expect(rules(cfg).last?["action"] == "reject")
        let listens = (cfg["inbounds"]?.arrayValue ?? []).compactMap { $0["tag"]?.stringValue }
        #expect(!listens.contains("probe-proxy"))
        #expect(cfg["dns"]?["servers"]?.arrayValue?.last?["detour"] == "isp-main")
    }

    @Test func pauseInProxyOnlyModeClosesEverything() throws {
        var (d, s) = try sample()
        d.pause = .indefinite
        let cfg = try build(d, s, .proxy)
        #expect(cfg["route"]?["final"] == "blocked")
        #expect(!rules(cfg).contains { $0["outbound"] == "direct" && $0["ip_cidr"] == nil && $0["ip_is_private"] == nil })
    }

    @Test func pauseDoesNotTouchTheSafeTest() throws {
        var (d, s) = try sample()
        d.pause = .indefinite
        let cfg = try KitExporter(data: d, secrets: s).buildConfig(mode: .mixed, rulesDir: "/tmp/r", test: true, fileExists: { _ in true })
        #expect(cfg["route"]?["final"] == "isp-main")
    }

    @Test func vpnOnlyNeverUsesTheProxy() throws {
        let (d, s) = try sample()
        let cfg = try build(d, s, .vpn)
        try dump(cfg, "vpn")
        #expect(!(cfg["outbounds"]?.arrayValue ?? []).contains { $0["tag"] == "isp-main" })
        #expect(cfg["dns"]?["servers"]?.arrayValue?.last?["detour"] == "vpn-auto")
    }

    @Test(arguments: [RoutingMode.proxy, .vpn]) func singleRouteModesHaveNoAppleException(_ mode: RoutingMode) throws {
        let (d, s) = try sample()
        let cfg = try build(d, s, mode)
        #expect(!rules(cfg).contains { $0["process_path"] != nil })
        #expect(!dns(cfg).contains { $0["domain_suffix"]?.stringArray.contains("apple.com") == true })
    }

    @Test func namesAreNeverSentInClearText() throws {
        let (d, s) = try sample()
        let cfg = try build(d, s)
        try dump(cfg, "mixed")
        for server in cfg["dns"]?["servers"]?.arrayValue ?? [] { #expect(server["type"] == "https") }
        #expect(cfg["dns"]?["final"] == "dns-proxy")
    }

    @Test func namesFollowTheirRule() throws {
        func rule(_ item: JSONValue) -> JSONValue? {
            KitConfigBuilder.dnsRule(for: item, activeTags: ["direct", "isp-main", "vpn-auto"])
        }
        #expect(rule(["outbound": "direct", "process_name": ["Music"]]) == ["process_name": ["Music"], "server": "dns-direct"])
        #expect(rule(["outbound": "direct", "process_name": ["Music"], "domain_suffix": ["ya.ru"]])
                == ["process_name": ["Music"], "domain_suffix": ["ya.ru"], "server": "dns-direct"])
        #expect(rule(["outbound": "vpn-auto", "domain_suffix": ["t.me"]])?["server"] == "dns-proxy")
        #expect(rule(["outbound": "block", "rule_set": ["geosite-ads"]])?["server"] == "dns-proxy")
        // Conditions a lookup cannot check never open a direct lookup.
        #expect(rule(["outbound": "direct", "process_name": ["Music"], "port": [443]]) == nil)
        #expect(rule(["outbound": "direct", "process_name": ["Music"], "ip_cidr": ["1.2.3.0/24"]]) == nil)
        #expect(rule(["outbound": "direct", "rule_set": ["geoip-ru"]]) == nil)
        #expect(rule(["outbound": "gone", "domain": ["a.com"]]) == nil)
    }

    @Test func noProxyNoVPNMeansNoDirectLookups() throws {
        var (d, s) = try sample()
        d.activeProxyID = nil
        d.activeVPNID = nil
        d.routing.defaultRoute = .block
        let cfg = try build(d, s)
        try dump(cfg, "blocked")
        #expect(cfg["dns"]?["servers"]?.arrayValue?.last?["detour"] == "blocked")
    }

    @Test func wallHoldsIPv6AndEncryptedDNS() {
        let lines = KitPaths.killSwitchRules.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let blocks = lines.filter { $0.hasPrefix("block") }
        #expect(blocks.contains { $0.contains("inet6") })
        #expect(blocks.contains { $0.contains("853") })
    }

    @Test func wallStandsBeforeTheProxy() throws {
        let plist = try #require(try PropertyListSerialization.propertyList(from: Data(KitPaths.wallDaemonPlist().utf8), format: nil) as? [String: Any])
        #expect(plist["RunAtLoad"] as? Bool == true)
        #expect(plist["Label"] as? String == KitPaths.wallLabel)
        #expect(KitPaths.wallScript.contains("pfctl"))
        #expect(KitPaths.rescueScriptText.contains(KitPaths.wallLabel))
    }
}
