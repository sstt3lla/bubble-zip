import Foundation
import Testing
@testable import BubbleZipCore

@Suite struct LinkParserTests {
    @Test func socksWithCredentials() {
        guard case .proxy(let p) = LinkParser.detect("socks5://alex:se:cret@185.143.0.12:1080#Main%20Proxy") else {
            Issue.record("not a proxy"); return
        }
        #expect(p.host == "185.143.0.12")
        #expect(p.port == 1080)
        #expect(p.username == "alex")
        #expect(p.password == "se:cret")
        #expect(p.name == "Main Proxy")
    }

    @Test func bareHostPortIsSocks() {
        guard case .proxy(let p) = LinkParser.detect("user:pass@10.0.0.2:9050") else { Issue.record(); return }
        #expect(p.scheme == .socks5)
        #expect(p.username == "user")
    }

    @Test func httpProxyVersusSubscription() {
        if case .proxy(let p) = LinkParser.detect("http://u:p@1.2.3.4:3128") { #expect(p.scheme == .http) }
        else { Issue.record("expected http proxy") }
        if case .subscription = LinkParser.detect("https://lumen.example/sub/abc") {} else { Issue.record("expected subscription") }
        if case .subscription = LinkParser.detect("http://sub.example:8080/api/sub?token=1") {} else { Issue.record("expected subscription") }
    }

    @Test func invalidInputs() {
        for s in ["", "hello world", "ftp://x", "socks5://host", "socks5://host:99999"] {
            if case .invalid = LinkParser.detect(s) {} else { Issue.record("\(s) should be invalid") }
        }
    }

    @Test func vlessRealityAndUnsupported() {
        let ok = LinkParser.parseVLESS("vless://uuid-1@203.0.113.2:443?security=reality&sni=a.com&fp=chrome&pbk=KEY&sid=ab&type=grpc&serviceName=svc#NL%202")
        #expect(ok.name == "NL 2")
        #expect(ok.outbound?["tls"]?["reality"]?["public_key"] == "KEY")
        #expect(ok.outbound?["transport"]?["service_name"] == "svc")
        let x = LinkParser.parseVLESS("vless://u@h.example:443?type=quic#X")
        #expect(x.outbound == nil)
        #expect(x.unsupportedReason == "They use the quic transport")
        let noKey = LinkParser.parseVLESS("vless://u@h.example:443?security=reality#R")
        #expect(noKey.outbound == nil)
    }

    @Test func subscriptionBase64() throws {
        let links = try LinkParser.subscriptionLinks(from: SandboxEngine.lumenSubscription)
        #expect(links.count == 13)
        let parsed = LinkParser.servers(fromLinks: links)
        #expect(parsed.servers.filter(\.isSupported).count == 4)
        #expect(parsed.outbounds.count == 4)
        #expect(throws: LinkError.noServers) { try LinkParser.subscriptionLinks(from: "garbage") }
    }
}

@Suite struct ExporterTests {
    func sample() throws -> (AppData, MemorySecretStore) {
        let s = MemorySecretStore()
        return (try SampleData.make(secrets: s), s)
    }

    func build(_ d: AppData, _ s: SecretStore, _ mode: RoutingMode) throws -> JSONValue {
        try KitExporter(data: d, secrets: s, clashSecret: "c").buildConfig(mode: mode, rulesDir: "/tmp/r", fileExists: { _ in true })
    }

    @Test func mixedUsesRulesAndProxyDefault() throws {
        let (d, s) = try sample()
        let cfg = try build(d, s, .split)
        #expect(cfg["route"]?["final"] == "isp-main")
        let rules = cfg["route"]?["rules"]?.arrayValue ?? []
        #expect(rules.contains { $0["port"] == [22] && $0["outbound"] == "vpn-auto" })
        #expect(rules.contains { $0["process_name"]?.stringArray.contains("Telegram") == true })
        #expect(!rules.contains { $0["process_name"]?.stringArray.contains("youtube.com") == true })
        // Password comes from the secret store.
        let proxy = cfg["outbounds"]?.arrayValue?.first { $0["tag"] == "isp-main" }
        #expect(proxy?["password"] == "sandbox-password")
        #expect(cfg["experimental"]?["clash_api"]?["secret"] == "c")
        // VPN: selector over urltest and the four supported servers.
        let sel = cfg["outbounds"]?.arrayValue?.first { $0["tag"] == "vpn-auto" }
        #expect(sel?["type"] == "selector")
        #expect(sel?["outbounds"]?.arrayValue?.count == 5)
    }

    @Test func proxyAndVPNModesIgnoreRules() throws {
        let (d, s) = try sample()
        let p = try build(d, s, .proxy)
        #expect(p["route"]?["final"] == "isp-main")
        // Only the IP-score probe port may lead to the VPN in Proxy mode.
        #expect(!(p["route"]?["rules"]?.arrayValue ?? []).contains { $0["outbound"] == "vpn-auto" && $0["inbound"] == nil })
        let v = try build(d, s, .vpn)
        #expect(v["route"]?["final"] == "vpn-auto")
        #expect(v["dns"]?["servers"]?.arrayValue?.last?["detour"] == "vpn-auto")
    }

    @Test func manualServerBecomesSelectorDefault() throws {
        var (d, s) = try sample()
        let id = d.subscriptions[0].supportedServers[1].id
        d.subscriptions[0].selection = .server(id)
        let cfg = try build(d, s, .split)
        let sel = cfg["outbounds"]?.arrayValue?.first { $0["tag"] == "vpn-auto" }
        #expect(sel?["default"]?.stringValue == id)
    }

    @Test func blockRuleRejects() throws {
        var (d, s) = try sample()
        d.routing.ruleSets[3].isEnabled = true
        let cfg = try build(d, s, .split)
        let rules = cfg["route"]?["rules"]?.arrayValue ?? []
        #expect(rules.contains { $0["rule_set"] == ["geosite-category-ads-all"] && $0["action"] == "reject" })
        let defs = cfg["route"]?["rule_set"]?.arrayValue?.compactMap { $0["tag"]?.stringValue } ?? []
        #expect(defs.contains("geosite-category-ads-all"))
    }

    @Test func missingConnectionsAreReported() throws {
        var (d, s) = try sample()
        d.activeProxyID = nil
        #expect(throws: KitExporter.ExportError.noProxy) { try build(d, s, .proxy) }
        d.activeVPNID = nil
        #expect(throws: KitExporter.ExportError.noVPN) { try build(d, s, .vpn) }
        d.routing.defaultRoute = .direct
        let cfg = try build(d, s, .split)
        #expect(cfg["route"]?["final"] == "direct")
    }

    @Test func localNetworkToggle() throws {
        var (d, s) = try sample()
        d.routing.localNetworkDirect = false
        let cfg = try build(d, s, .split)
        let rules = cfg["route"]?["rules"]?.arrayValue ?? []
        #expect(!rules.contains { $0["ip_is_private"] == true })
    }

    @Test func missingRuleFileFails() throws {
        let (d, s) = try sample()
        #expect(throws: KitConfigBuilder.BuildError.self) {
            try KitExporter(data: d, secrets: s).buildConfig(mode: .split, rulesDir: "/nonexistent", fileExists: { _ in false })
        }
    }
}

@Suite struct StorageTests {
    @Test func roundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bz-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let secrets = FileSecretStore(url: dir.appendingPathComponent("secrets.json"))
        let data = try SampleData.make(secrets: secrets)
        let store = DataStore(directory: dir)
        try store.save(data)
        #expect(try store.load() == data)
        let perms = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? NSNumber
        #expect(perms?.intValue == 0o600)
        #expect(try secrets.get(data.proxies[0].secretKey) == "sandbox-password")
        // No secret ends up in the plain document.
        let text = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(!text.contains("sandbox-password"))
        #expect(!text.contains("00000000-0000-4000"))
    }
}

@Suite struct SandboxEngineTests {
    @Test func lifecycle() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bz-sb-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let e = SandboxEngine(directory: dir, delay: .milliseconds(1))
        e.mutate { $0.installed = false }
        var s = await e.snapshot()
        #expect(!s.serviceInstalled)
        let secrets = MemorySecretStore()
        let d = try SampleData.make(secrets: secrets)
        let cfg = try KitExporter(data: d, secrets: secrets).buildConfig(mode: .split, rulesDir: "/r", fileExists: { _ in true })
        try await e.install(config: cfg.encoded())
        s = await e.snapshot()
        #expect(s.serviceRunning && s.wallLoaded)
        let fastest = await e.currentServer(group: "vpn-fastest")
        #expect(fastest?.contains("netherlands-2") == true)
        #expect(await e.latency(tag: "isp-main", host: "185.143.0.12", port: 1080) == 46)
        #expect(await e.latency(tag: "isp-main", host: "45.77.200.31", port: 1080) == nil)
        e.mutate { $0.anchorInPFConf = false }
        s = await e.snapshot()
        #expect(!s.anchorInPFConf && !s.wallLoaded)
        try await e.repairLeakProtection()
        #expect(await e.snapshot().wallLoaded)
        try await e.stop()
        s = await e.snapshot()
        #expect(!s.serviceRunning && !s.wallLoaded)
        let log = try await e.log(lines: 20)
        #expect(log.contains { $0.contains("[sandbox] sing-box stopped, wall down") })
    }

    @Test func safeTestFailsOnDeadProxy() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bz-sb-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let e = SandboxEngine(directory: dir, delay: .milliseconds(1))
        let secrets = MemorySecretStore()
        var d = try SampleData.make(secrets: secrets)
        d.activeProxyID = d.proxies[2].id   // Work Proxy: not responding
        let cfg = try KitExporter(data: d, secrets: secrets).buildConfig(mode: .split, rulesDir: "/r", test: true, fileExists: { _ in true })
        let ok = await e.runSafeTest(config: try cfg.encoded(), hasVPN: true) { _ in }
        #expect(!ok)
    }
}

@Suite struct UpdateTests {
    @Test func versions() {
        #expect(UpdateChecker.isNewer("2.1", than: "2.0.1"))
        #expect(UpdateChecker.isNewer("v2.0.10", than: "2.0.9"))
        #expect(!UpdateChecker.isNewer("2.0", than: "2.0.0"))
        #expect(!UpdateChecker.isNewer("1.9", than: "2.0"))
        #expect(UpdateChecker.notes(fromBody: "## What's new\n- One\n* Two\ntext") == ["One", "Two"])
    }

    @Test func notesInTheLanguageOfTheApp() {
        let body = "## Скачать\n- Ссылка\n## Что нового в 2.7.8\n- Один\n- Два\n## What’s new in 2.7.8\n- One\n### Package\n- Inside"
        #expect(UpdateChecker.notes(fromBody: body, language: .ru) == ["Один", "Два"])
        #expect(UpdateChecker.notes(fromBody: body, language: .en) == ["One"])
        #expect(UpdateChecker.notes(fromBody: "## What's new\n- One", language: .ru) == ["One"])
        #expect(UpdateChecker.notes(ofInstalled: "2.7.8", from: body, language: .ru) == ["Один", "Два"])
        #expect(UpdateChecker.notes(ofInstalled: "2.7.9", from: body, language: .ru).isEmpty)
    }

    @Test func saysOnceThatItWasUpdated() {
        #expect(UpdateChecker.wasUpdated(from: nil, to: "2.7.8", setupCompleted: true))
        #expect(!UpdateChecker.wasUpdated(from: nil, to: "2.7.8", setupCompleted: false))
        #expect(UpdateChecker.wasUpdated(from: "2.7.8", to: "2.7.9", setupCompleted: true))
        #expect(!UpdateChecker.wasUpdated(from: "2.7.8", to: "2.7.8", setupCompleted: true))
        #expect(!UpdateChecker.wasUpdated(from: "2.7.9", to: "2.7.8", setupCompleted: true))
    }

    /// 2.7.7 refuses a file without this field and would set the saved connections aside.
    @Test func olderVersionsStillReadTheSettings() throws {
        let saved = try JSONValue.parse(JSONEncoder().encode(AppSettings()))
        #expect(saved["autoInstallUpdates"]?.boolValue == false)
    }

    @Test func privateAddresses() {
        #expect(SystemSnapshot.isPrivate("192.168.1.1"))
        #expect(SystemSnapshot.isPrivate("172.20.0.1"))
        #expect(!SystemSnapshot.isPrivate("172.32.0.1"))
        #expect(!SystemSnapshot.isPrivate("1.1.1.1"))
    }
}

@Suite struct SandboxTrafficTests {
    /// Regression: in VPN mode the final outbound is the VPN tag (duplicate key crash).
    @Test(arguments: [RoutingMode.split, .proxy, .vpn])
    func trafficInEveryMode(mode: RoutingMode) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bz-tr-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let e = SandboxEngine(directory: dir, delay: .milliseconds(1))
        let secrets = MemorySecretStore()
        let d = try SampleData.make(secrets: secrets)
        let cfg = try KitExporter(data: d, secrets: secrets).buildConfig(mode: mode, rulesDir: "/r", fileExists: { _ in true })
        try await e.install(config: cfg.encoded())
        let t = await e.traffic()
        #expect(t != nil)
        #expect((t?.bytes.values.reduce(0, +) ?? 0) > 0)
    }
}

@Suite struct SecretFieldsTests {
    @Test func addressesStayOffDisk() throws {
        let secrets = MemorySecretStore()
        let data = try SampleData.make(secrets: secrets)
        let onDisk = try SecretFields.strip(data, secrets: secrets)
        let text = String(decoding: try JSONEncoder().encode(onDisk), as: UTF8.self)
        for p in data.proxies {
            #expect(!text.contains(p.host))
            if let u = p.username { #expect(!text.contains("\"\(u)\"")) }
        }
        var back = onDisk
        SecretFields.hydrate(&back, secrets: secrets)
        #expect(back == data)
    }
}
