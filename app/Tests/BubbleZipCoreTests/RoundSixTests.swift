import Foundation
import Testing
@testable import BubbleZipCore

@Suite struct BareProxyTests {
    func draft(_ s: String, _ scheme: ProxyScheme? = nil) -> ProxyDraft? {
        if case .proxy(let d) = LinkParser.detect(s, proxyScheme: scheme) { return d }
        return nil
    }

    @Test func providerFormats() {
        for s in ["alex:pa:ss@185.143.0.12:1080", "185.143.0.12:1080:alex:pa:ss", "185.143.0.12:1080@alex:pa:ss"] {
            let d = draft(s)
            #expect(d?.host == "185.143.0.12", "\(s)")
            #expect(d?.port == 1080, "\(s)")
            #expect(d?.username == "alex", "\(s)")
            #expect(d?.password == "pa:ss", "\(s)")
        }
        let tail = draft("alex:secret:proxy.example.com:8000")
        #expect(tail?.host == "proxy.example.com" && tail?.port == 8000 && tail?.username == "alex" && tail?.password == "secret")
        #expect(draft("185.143.0.12:1080")?.username == nil)
    }

    @Test func pickerDecidesTheType() {
        #expect(draft("alex:p@185.143.0.12:1080")?.scheme == .socks5)
        #expect(draft("alex:p@185.143.0.12:1080", .http)?.scheme == .http)
        #expect(LinkParser.explicitProxyScheme("http://alex:p@185.143.0.12:8080") == .http)
        #expect(LinkParser.explicitProxyScheme("socks5://185.143.0.12:1080") == .socks5)
        #expect(LinkParser.explicitProxyScheme("alex:p@185.143.0.12:1080") == nil)
        // Subscriptions and VLESS are untouched by the picker.
        if case .subscription = LinkParser.detect("https://lumen.example/sub/x", proxyScheme: .http) {} else { Issue.record("subscription") }
    }
}

@Suite struct IPPassportTests {
    @Test func onlyPublicAddresses() {
        #expect(IPPassport.canonical("1.1.1.1") == "1.1.1.1")
        #expect(IPPassport.canonical("2606:4700:4700::1111") == "2606:4700:4700::1111")
        for bad in ["10.0.0.1", "192.168.1.1", "127.0.0.1", "169.254.1.1", "100.64.0.1", "224.0.0.1", "203.0.113.5",
                    "1.1.1.1:80", "http://1.1.1.1", "example.com", "1.1.1.0/24", "fe80::1%en0", "::1", "2001:db8::1", "fd00::1"] {
            #expect(IPPassport.canonical(bad) == nil, "\(bad)")
        }
        #expect(IPPassport.masked("185.143.0.12") == "185.143.xxx.12")
    }

    func json(_ v: JSONValue) -> Data { (try? v.encoded(pretty: false)) ?? Data() }

    func answers(ip: String, hosting: Bool = false, proxy: Bool = false, vpn: Bool = false, spam: Bool = false, score: Int = 3, ipinfoCountry: String = "FR") -> [IPPassport.Source: Data] {
        [
            .ripeNetwork: json(["data": ["prefix": "185.143.0.0/22", "asns": ["12876"]]]),
            .ripePrefix: json(["data": ["asns": [["asn": 12876, "holder": "Example"]]]]),
            .ripeWhois: json(["data": ["records": [[["key": "netname", "value": "EXAMPLE-FR"], ["key": "country", "value": "FR"]]]]]),
            .ipapiIs: json(["ip": .string(ip), "location": ["country_code": "FR", "city": "Paris"], "asn": ["asn": 12876]]),
            .ip2location: json(["ip": .string(ip), "country_code": "FR", "city_name": "Paris", "asn": "12876", "is_proxy": .bool(proxy)]),
            .proxycheck: json(["status": "ok", ip: ["network": ["asn": "AS12876", "provider": "Example", "type": "Residential"],
                                                     "location": ["country_code": "FR", "city_name": "Paris", "timezone": "Europe/Paris"],
                                                     "detections": ["vpn": false, "proxy": .bool(proxy), "tor": false, "hosting": .bool(hosting)]]]),
            .ipquery: json(["ip": .string(ip), "isp": ["asn": "AS12876", "org": "Example"],
                            "location": ["country_code": "FR", "city": "Paris", "timezone": "Europe/Paris"],
                            "risk": ["is_vpn": .bool(vpn), "is_proxy": false, "is_tor": false, "is_datacenter": .bool(hosting), "is_mobile": false]]),
            .stopForumSpam: json(["success": 1, "ip": ["value": .string(ip), "appears": .number(spam ? 1 : 0), "asn": 12876, "country": "fr"]]),
            .ipinfo: json(["ip": .string(ip), "country": .string(ipinfoCountry), "city": "Paris", "org": "AS12876 Example"]),
            .scamalytics: Data("{\"ip\":\"\(ip)\",\"score\":\"\(score)\",\"risk\":\"low\"}".utf8),
        ]
    }

    @Test func verdicts() {
        let ip = "185.143.0.12"
        let clean = IPPassport.evaluate(ip: ip, answers: answers(ip: ip))
        #expect(clean.level == .clean)
        #expect((clean.score ?? 0) >= 90)
        #expect(clean.maskedIP == "185.143.xxx.12")

        let hosting = IPPassport.evaluate(ip: ip, answers: answers(ip: ip, hosting: true))
        #expect(hosting.level == .borderline)
        // A VPN server is expected to be in a data centre.
        #expect(IPPassport.evaluate(ip: ip, answers: answers(ip: ip, hosting: true), expectHosting: true).level == .clean)

        #expect(IPPassport.evaluate(ip: ip, answers: answers(ip: ip, proxy: true)).level == .flagged)
        #expect(IPPassport.evaluate(ip: ip, answers: answers(ip: ip, score: 20)).level == .borderline)
        #expect(IPPassport.evaluate(ip: ip, answers: answers(ip: ip, score: 50)).level == .flagged)
        #expect(IPPassport.evaluate(ip: ip, answers: answers(ip: ip, ipinfoCountry: "DE")).score == 90)   // one odd database is common
        #expect(IPPassport.evaluate(ip: ip, answers: [:]).level == .unknown)
        #expect(clean.timezone == "Europe/Paris")
    }

    /// Every lost point is named, and a VPN mark is always shown and never "good".
    @Test func everyMinusIsExplained() {
        let ip = "185.143.0.12"
        for a in [answers(ip: ip), answers(ip: ip, vpn: true), answers(ip: ip, hosting: true, proxy: true, vpn: true, spam: true, score: 80),
                  answers(ip: ip, ipinfoCountry: "DE")] {
            let r = IPPassport.evaluate(ip: ip, answers: a)
            #expect(r.score == max(0, 100 - r.findings.map(\.cost).reduce(0, +)))
            #expect(r.findings.allSatisfy { !$0.title.isEmpty && !$0.meaning.isEmpty })
        }
        let marked = IPPassport.evaluate(ip: ip, answers: answers(ip: ip, vpn: true), expectHosting: true)
        #expect(marked.level == .borderline)
        #expect(marked.findings.contains { $0.kind == .vpnMark && $0.cost > 0 })
        #expect(IPPassport.evaluate(ip: ip, answers: answers(ip: ip, spam: true)).level == .borderline)
    }

    /// The flat answer of api.ipapi.is, as it was on 2026-12-22.
    @Test func flatIpapiAnswer() {
        let ip = "185.143.0.12"
        let row = IPPassport.read(.ipapiIs, json(["ip": .string(ip), "company": "OVH SAS", "asn": "AS16276 OVH SAS", "city": "Gravelines",
                                                  "country": "France", "timezone": "Europe/Paris"]), ip: ip)
        #expect(row.asn == "16276")
        #expect(row.org == "OVH SAS")
        #expect(row.country == "FR")
        #expect(IPPassport.Facts([row]).timezones[.ipapiIs] == "Europe/Paris")
    }

    /// Rented ranges are registered far away; that says nothing about where the address is.
    @Test func theCountryOfRegistrationIsNotTheLocation() {
        let ip = "185.143.0.12"
        var a = answers(ip: ip)
        a[.ripeWhois] = json(["data": ["records": [[["key": "netname", "value": "EXAMPLE"], ["key": "country", "value": "SC"]]]]])
        #expect(IPPassport.evaluate(ip: ip, answers: a).score == 100)
    }

    /// A service that is silent today must not move the score of the same address.
    @Test func aSilentServiceKeepsTheScore() {
        let ip = "185.143.0.12", now = Date()
        let full = IPPassport.evaluate(ip: ip, answers: answers(ip: ip, proxy: true, score: 20), now: now)
        var less = answers(ip: ip, proxy: true, score: 20)
        less[.proxycheck] = nil; less[.scamalytics] = nil
        let later = now.addingTimeInterval(2 * 86400)
        let kept = IPPassport.evaluate(ip: ip, answers: less, previous: full, now: later)
        #expect(kept.score == full.score)
        #expect(kept.rows.first { $0.source == .proxycheck }?.answered == now)
        #expect(IPPassport.evaluate(ip: ip, answers: less, now: later).score != full.score)
        // Not forever, and never for another address.
        #expect(IPPassport.evaluate(ip: ip, answers: less, previous: full, now: now.addingTimeInterval(8 * 86400)).score != full.score)
        #expect(IPPassport.evaluate(ip: "185.143.0.13", answers: [:], previous: full, now: later).level == .unknown)
    }

    @Test func anOldReportIsCountedByTheNewRules() {
        let ip = "185.143.0.12"
        let new = IPPassport.evaluate(ip: ip, answers: answers(ip: ip, ipinfoCountry: "DE"))
        var old = new
        old.formula = nil; old.score = 60; old.level = .borderline
        #expect(IPPassport.rescored(old, expectHosting: false).score == new.score)
    }

    /// The mode was called "mixed" before 2.8.0.
    @Test func theOldNameOfSplitIsRead() throws {
        #expect(try JSONDecoder().decode([RoutingMode].self, from: Data("[\"mixed\",\"split\",\"vpn\"]".utf8)) == [.split, .split, .vpn])
        #expect(RoutingMode(name: "mixed") == .split)
        #expect(String(decoding: try JSONEncoder().encode([RoutingMode.split]), as: UTF8.self) == "[\"split\"]")
    }

    @Test func answersForAnotherAddressAreSkipped() {
        let ip = "185.143.0.12"
        var a = answers(ip: "185.143.0.99", hosting: true, proxy: true)
        a[.ripeNetwork] = nil; a[.ripePrefix] = nil; a[.ripeWhois] = nil
        let r = IPPassport.evaluate(ip: ip, answers: a)
        #expect(r.level == .unknown)
        #expect(r.rows.filter { $0.skipped == nil }.count <= 1)
    }

    @Test func reportKeepsNoAddress() throws {
        let ip = "185.143.0.12"
        let r = IPPassport.evaluate(ip: ip, answers: answers(ip: ip))
        let text = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        #expect(!text.contains(ip))
    }

    @Test func probePortsRouteBeforeRules() throws {
        let secrets = MemorySecretStore()
        let data = try SampleData.make(secrets: secrets)
        let cfg = try KitExporter(data: data, secrets: secrets).buildConfig(mode: .split, rulesDir: "/rules", fileExists: { _ in true })
        let inbounds = cfg["inbounds"]?.arrayValue ?? []
        #expect(inbounds.contains { $0["tag"] == "probe-proxy" && $0["listen_port"]?.intValue == KitExporter.probeProxyPort && $0["listen"] == "127.0.0.1" })
        #expect(inbounds.contains { $0["tag"] == "probe-vpn" && $0["listen_port"]?.intValue == KitExporter.probeVPNPort })
        let rules = cfg["route"]?["rules"]?.arrayValue ?? []
        #expect(rules.first?["outbound"] == .string(KitExporter.proxyTag))
        #expect(rules.dropFirst().first?["outbound"] == .string(KitExporter.vpnTag))
        // The safe test config has no probes.
        let test = try KitExporter(data: data, secrets: secrets).buildConfig(mode: .split, rulesDir: "/rules", test: true, fileExists: { _ in true })
        #expect(!(test["inbounds"]?.arrayValue ?? []).contains { $0["tag"] == "probe-proxy" })
    }

    @Test func sandboxProbeGoesThroughTheConnection() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bz-ip-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = SandboxEngine(directory: dir, delay: .milliseconds(1))
        engine.mutate { $0.running = true; $0.proxyIPFlagged = true }
        let ip = try #require(IPPassport.exitIP(from: try await engine.probe(IPPassport.selfLookup, via: .proxy)))
        var answers: [IPPassport.Source: Data] = [:]
        for s in IPPassport.Source.allCases { answers[s] = try await engine.probe(s.url(ip), via: .proxy) }
        #expect(IPPassport.evaluate(ip: ip, answers: answers).level == .flagged)
        let vip = try #require(IPPassport.exitIP(from: try await engine.probe(IPPassport.selfLookup, via: .vpn)))
        var v: [IPPassport.Source: Data] = [:]
        for s in IPPassport.Source.allCases { v[s] = try await engine.probe(s.url(vip), via: .vpn) }
        #expect(IPPassport.evaluate(ip: vip, answers: v, expectHosting: true).level == .borderline)
    }
}

struct DeviceRegionTests {
    @Test func rowsCompareTheMacWithTheAddress() {
        let ru = DeviceRegion(zone: TimeZone(identifier: "Europe/Moscow")!, region: "RU", language: "ru")
        #expect(ru.rows(country: "FR", timezone: "Europe/Paris").allSatisfy { $0.verdict == .differs })
        let fr = DeviceRegion(zone: TimeZone(identifier: "Europe/Paris")!, region: "FR", language: "fr")
        #expect(fr.rows(country: "FR", timezone: "Europe/Paris").allSatisfy { $0.verdict == .same })
        #expect(ru.rows(country: nil, timezone: nil).allSatisfy { $0.verdict == .unknown })
    }
}
