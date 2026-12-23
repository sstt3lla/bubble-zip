import Foundation
import Testing
@testable import BubbleZipCore

/// 2.4.0: Apple services go direct, everything else stays behind the wall, and XHTTP
/// servers run through Xray without giving it a way out of its own.
@Suite struct DirectAndBridgeTests {
    static let link = "vless://0b9e4d5c-6f1a-4c55-9d1e-2f3a4b5c6d7e@xhttp.example.com:8443?type=xhttp&security=reality&pbk=jNXHt1yRo0vDuchQlIP6Z0ZvjT3KtzVI-T4E7RoLJS0&sid=0123abcd&sni=www.example.com&fp=chrome&path=%2Fup&mode=auto#XHTTP"

    static let tcpLink = "vless://0b9e4d5c-6f1a-4c55-9d1e-2f3a4b5c6d7e@tcp.example.com:443?type=tcp&security=reality&pbk=jNXHt1yRo0vDuchQlIP6Z0ZvjT3KtzVI-T4E7RoLJS0&sid=0123abcd&sni=www.example.com&fp=chrome#TCP"

    func sample(xhttp: Bool = false, link: String? = nil) throws -> (AppData, MemorySecretStore) {
        let s = MemorySecretStore()
        var d = try SampleData.make(secrets: s)
        if let link = link ?? (xhttp ? Self.link : nil) {
            let parsed = LinkParser.servers(fromLinks: [link])
            let server = try #require(parsed.servers.first)
            #expect(server.isSupported)
            d.subscriptions = [d.subscriptions[0]]
            d.activeVPNID = d.subscriptions[0].id
            d.subscriptions[0].servers = parsed.servers
            d.subscriptions[0].selection = .automatic
            try s.set(d.subscriptions[0].outboundsSecretKey,
                      String(decoding: try JSONValue.object(parsed.outbounds).encoded(pretty: false), as: UTF8.self))
        }
        return (d, s)
    }

    func service(_ d: AppData, _ s: SecretStore, _ mode: RoutingMode = .split, test: Bool = false) throws -> ServiceConfig {
        try KitExporter(data: d, secrets: s, clashSecret: "c").buildService(mode: mode, rulesDir: "/tmp/r", test: test, fileExists: { _ in true })
    }

    func rules(_ c: JSONValue) -> [JSONValue] { c["route"]?["rules"]?.arrayValue ?? [] }

    // MARK: Apple

    // "Proxy only" and "VPN only" have no Apple exception at all: see LeakTests.
    @Test(arguments: [RoutingMode.split]) func appleNeedsProgramAndAddress(mode: RoutingMode) throws {
        let (d, s) = try sample()
        let direct = rules(try service(d, s, mode).singBox).filter {
            $0["outbound"] == "direct" && $0["domain_suffix"]?.stringArray.contains("apple.com") == true
        }
        #expect(direct.count == 2)
        for r in direct { #expect(r["process_path"]?.stringArray.isEmpty == false) }
        // Any program can ask nsurlsessiond to download, so a plain-HTTP name is not enough.
        let shared = direct.filter { $0["process_path"]?.stringArray.contains(AppleDirect.sharedDownloader) == true }
        #expect(shared.count == 1)
        #expect(shared.first?["protocol"] != nil)
    }

    @Test func noBrowserOrShellToolIsTrusted() {
        for path in AppleDirect.services + [AppleDirect.sharedDownloader] {
            #expect(path.hasPrefix("/System/") || path.hasPrefix("/usr/libexec/"))
            for bad in ["curl", "WebKit", "Safari", "python", "osascript"] { #expect(!path.contains(bad)) }
        }
    }

    @Test func privateRelayIsDecidedBeforeApple() throws {
        let (d, s) = try sample()
        let all = rules(try service(d, s).singBox)
        let relay = try #require(all.firstIndex { $0["domain_suffix"]?.stringArray.contains("mask.icloud.com") == true })
        let apple = try #require(all.firstIndex { $0["outbound"] == "direct" && $0["domain_suffix"]?.stringArray.contains("apple.com") == true })
        #expect(relay < apple)
        #expect(all[relay]["outbound"] != "direct")
    }

    @Test func appleSwitchOff() throws {
        var (d, s) = try sample()
        d.routing.appleDirect = false
        #expect(!rules(try service(d, s).singBox).contains { $0["process_path"]?.stringArray.contains("/usr/libexec/trustd") == true })
    }

    // MARK: automatic choice

    @Test func excludedServerStaysManual() throws {
        var (d, s) = try sample()
        let servers = d.subscriptions[0].supportedServers
        let excluded = d.subscriptions[0].setAutomatic(false, server: servers[0])
        #expect(excluded)
        d.subscriptions[0].selection = .automatic
        let obs = try service(d, s).singBox["outbounds"]?.arrayValue ?? []
        let auto = try #require(obs.first { $0["type"] == "urltest" })
        #expect(auto["outbounds"]?.stringArray.contains(servers[0].id) == false)
        #expect(auto["outbounds"]?.arrayValue?.count == servers.count - 1)
        let selector = try #require(obs.first { $0["type"] == "selector" })
        #expect(selector["outbounds"]?.stringArray.contains(servers[0].id) == true)
        // The last one cannot be taken out.
        for v in servers.dropFirst().dropLast() { _ = d.subscriptions[0].setAutomatic(false, server: v) }
        let last = d.subscriptions[0].setAutomatic(false, server: servers[servers.count - 1])
        #expect(!last)
        #expect(d.subscriptions[0].automaticServers.count == 1)
    }

    // MARK: Xray

    @Test func xrayHasNoWayOut() throws {
        let (d, s) = try sample(xhttp: true)
        let cfg = try service(d, s)
        let xray = try #require(cfg.xray)
        let obs = xray["outbounds"]?.arrayValue ?? []
        #expect(obs.first?["protocol"] == "blackhole")
        #expect(!obs.contains { $0["protocol"] == "freedom" })
        for o in obs where o["protocol"] == "vless" {
            #expect(o["streamSettings"]?["sockopt"]?["dialerProxy"] == "via")
        }
        for i in xray["inbounds"]?.arrayValue ?? [] { #expect(i["listen"] == "127.0.0.1") }
        // What comes back from Xray reaches the server's own address or nothing.
        let own = rules(cfg.singBox).filter { $0["inbound"]?.stringArray.contains("xray-in") == true }
        #expect(own.count == 2)
        #expect(own.first?["domain"]?.stringArray == ["xhttp.example.com"])
        #expect(own.first?["port"]?.arrayValue?.first?.intValue == 8443)
        #expect(own.last?["action"] == "reject")
    }

    @Test func testAndServicePortsDiffer() throws {
        let (d, s) = try sample(xhttp: true)
        func ports(_ c: ServiceConfig) -> Set<Int> { Set((c.xray?["inbounds"]?.arrayValue ?? []).compactMap { $0["port"]?.intValue }) }
        #expect(ports(try service(d, s)).isDisjoint(with: ports(try service(d, s, test: true))))
    }

    @Test func envelope() throws {
        let (plain, ps) = try sample(link: Self.tcpLink)
        let one = try service(plain, ps)
        #expect(one.xray == nil)
        #expect(try one.encoded() == one.singBox.encoded())
        let (d, s) = try sample(xhttp: true)
        let two = try service(d, s)
        let back = try ServiceConfig(decoding: try two.encoded())
        #expect(back == two)
        // An older helper looks for sing-box's own keys and must not find them.
        #expect(try JSONValue.parse(two.encoded())["outbounds"] == nil)
    }

    // MARK: the wall

    @Test func wallOpensOnlyDeviceLinks() {
        let lines = KitPaths.killSwitchRules.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        for link in ["awdl0", "llw0"] { #expect(lines.contains("pass quick on \(link) all no state")) }
        // Every permission names an interface, the sing-box group or a local address.
        for l in lines where l.hasPrefix("pass") {
            #expect(l.contains(" on ") || l.contains("group") || l.contains("127.0.0.0/8") || l.contains("::1") || l.contains("port"), "\(l)")
        }
        #expect(lines.contains { $0.hasPrefix("block") })
    }

    @Test func xrayRunsAsNobody() {
        #expect(KitPaths.runXrayScript.contains("-u nobody -g nobody"))
        #expect(!KitPaths.xrayDaemonPlist().contains("_singbox"))
    }
}
