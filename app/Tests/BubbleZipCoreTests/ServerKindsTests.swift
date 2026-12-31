import Foundation
import Testing
@testable import BubbleZipCore

/// 2.7.7: every ordinary kind of VPN server and every ordinary form of a subscription.
@Suite struct ServerKindsTests {
    static let fixtures = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
    /// The programs that ship inside the app (scripts/app/fetch-vendor.sh); without them the engine tests are skipped.
    static let vendor = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../build/vendor").standardizedFileURL
    static let hasEngines = ["sing-box", "xray"].allSatisfy { FileManager.default.isExecutableFile(atPath: vendor.appendingPathComponent($0).path) }

    static func ask(_ bin: String, _ args: [String]) -> ServerCheck.Ask {
        { config in
            let r = Shell.run(vendor.appendingPathComponent(bin).path, args, input: config)
            return r.status == 0 ? nil : r.reason
        }
    }
    static let singBox = ask("sing-box", ["check", "-c", "stdin"])
    static let xray = ask("xray", ["run", "-test", "-config", "stdin:"])

    func cases() throws -> [String: String] {
        let json = try JSONValue.parse(try Data(contentsOf: Self.fixtures.appendingPathComponent("subscriptions.json")))
        return try #require(json.objectValue).compactMapValues(\.stringValue)
    }

    /// The Windows app reads the same subscriptions and must come to the same file.
    /// After a change: BZ_WRITE_GOLDEN=1 swift test --filter ServerKindsTests, then read the difference.
    @Test func everySubscriptionIsReadAsExpected() throws {
        var out: [String: JSONValue] = [:]
        for (name, body) in try cases() {
            do {
                let r = try LinkParser.servers(fromSubscription: body)
                out[name] = .array(r.servers.map { s in
                    var o: [String: JSONValue] = ["id": .string(s.id), "name": .string(s.name)]
                    if let ob = r.outbounds[s.id] {
                        o["outbound"] = ob
                        let real = XrayBridge.opened(ob)
                        if XrayBridge.carries(real) {
                            let c = XrayBridge.config(servers: [(s.id, real)], ports: .service)["outbounds"]?.arrayValue?.first { $0["tag"]?.stringValue == s.id }
                            o["xray"] = c
                        }
                    } else { o["reason"] = .string(s.unsupportedReason ?? "") }
                    return .object(o)
                })
                #expect(r.servers.allSatisfy { $0.isSupported == (r.outbounds[$0.id] != nil) })
            } catch let e as LinkError {
                out[name] = ["error": .string(e.localizedDescription)]
            }
        }
        let golden = "subscriptions-expected.json"
        if ProcessInfo.processInfo.environment["BZ_WRITE_GOLDEN"] != nil {
            let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(golden)")
            try JSONValue.object(out).encoded().write(to: file)
            return
        }
        let expected = try #require(try JSONValue.parse(try Data(contentsOf: Self.fixtures.appendingPathComponent(golden))).objectValue)
        for (name, value) in out { #expect(value == expected[name], "\(name)") }
        #expect(out.count == expected.count)
    }

    @Test(.enabled(if: hasEngines)) func theEnginesTakeEveryServer() throws {
        for (name, body) in try cases() {
            guard let r = try? LinkParser.servers(fromSubscription: body) else { continue }
            var refused = try ServerCheck.refused(r.outbounds, singBox: Self.singBox, xray: Self.xray)
            // Keys in the examples are made up; these two need real ones.
            refused = refused.filter { id, _ in !["encrypted", "pin", "hy2-pin"].contains { id.contains($0) } }
            #expect(refused.isEmpty, "\(name): \(refused)")
        }
    }

    @Test(.enabled(if: hasEngines)) func oneBadServerDoesNotTakeTheOthers() throws {
        func trojan(_ i: Int) -> JSONValue {
            ["type": "trojan", "server": .string("h\(i).example"), "server_port": 443, "password": "p", "tls": ["enabled": true]]
        }
        var all = Dictionary(uniqueKeysWithValues: (0..<60).map { ("vless-\($0)", trojan($0)) })
        all["bad-1"] = ["type": "trojan", "server": "h", "server_port": 443, "password": "p", "tls": ["enabled": true, "utls": ["enabled": true, "fingerprint": "no-such"]]]
        all["bad-2"] = ["type": "shadowsocks", "server": "h", "server_port": 443, "password": "x", "method": "2022-blake3-aes-128-gcm"]
        for i in 0..<9 { all["x-\(i)"] = XrayBridge.sealed(LinkParser.parseServer("vless://11111111-2222-4333-8444-555555555555@h:1?type=kcp").outbound!) }
        all["x-bad"] = XrayBridge.sealed(LinkParser.parseServer("vless://11111111-2222-4333-8444-555555555555@h:1?encryption=nonsense").outbound!)
        let refused = try ServerCheck.refused(all, singBox: Self.singBox, xray: Self.xray)
        #expect(Set(refused.keys) == ["bad-1", "bad-2", "x-bad"])
    }

    @Test func nothingIsLeftOutWhenTheEnginesCannotBeAsked() {
        #expect(throws: EngineError.self) {
            try ServerCheck.refused(["a": ["type": "trojan"]], singBox: { _ in throw EngineError.singBoxMissing }, xray: { _ in nil })
        }
    }

    /// 2.7.6 starts Xray for VLESS over XHTTP only. It must skip the other Xray servers, not fail on them.
    @Test func olderVersionsSkipWhatTheyCannotStart() throws {
        let r = try LinkParser.servers(fromSubscription: try #require(try cases()["links"]))
        for (id, ob) in r.outbounds {
            let real = XrayBridge.opened(ob)
            let old = real["transport"]?["type"] == "xhttp" && real["type"] == "vless"
            #expect((ob.objectValue != nil) == (!XrayBridge.carries(real) || old), "\(id)")
        }
    }

    @Test func localPasswordsCannotBeGuessed() throws {
        let a = LinkParser.parseServer("trojan://one@t.example:443?type=xhttp").outbound!
        let b = LinkParser.parseServer("trojan://two@t.example:443?type=xhttp").outbound!
        #expect(XrayBridge.password([("t", a)]) != XrayBridge.password([("t", b)]))
        #expect(XrayBridge.localUUID(tag: "t", outbound: a) != XrayBridge.localUUID(tag: "t", outbound: b))
    }

    /// Xray gets out through sing-box only, whatever carries the server.
    @Test func everyXrayServerGoesBackThroughSingBox() throws {
        let r = try LinkParser.servers(fromSubscription: try #require(try cases()["links"]))
        let carried = r.outbounds.mapValues(XrayBridge.opened).filter { XrayBridge.carries($0.value) }.map { ($0.key, $0.value) }
        #expect(carried.count >= 9)
        for ob in XrayBridge.config(servers: carried, ports: .service)["outbounds"]?.arrayValue ?? [] where !["drop", "via"].contains(ob["tag"]?.stringValue) {
            #expect(ob["streamSettings"]?["sockopt"]?["dialerProxy"] == "via")
        }
    }

    @Test func reportsHideNewSecrets() throws {
        let secrets = MemorySecretStore()
        var d = try SampleData.make(secrets: secrets)
        let links = ["hy2://hy-secret-1@hidden.example:443?obfs=salamander&obfs-password=obfs-secret-1",
                     "trojan://trojan-secret-1@hidden2.example:443?type=xhttp", "vless://11111111-2222-4333-8444-555555555555@hidden3.example:1?type=kcp&seed=seed-secret-1&headerType=none"]
        let r = LinkParser.servers(fromLinks: links)
        d.subscriptions[0].servers = r.servers
        try secrets.set(d.subscriptions[0].outboundsSecretKey, String(decoding: try JSONValue.object(r.outbounds).encoded(), as: UTF8.self))
        let redactor = Redactor.make(data: d, secrets: secrets)
        for word in ["hy-secret-1", "obfs-secret-1", "trojan-secret-1", "seed-secret-1", "hidden.example", "hidden2.example", "hidden3.example"] {
            #expect(!redactor.redact("x \(word) y").contains(word), "\(word)")
        }
        #expect(!redactor.redact("see hy2://abc@h:1").contains("abc"))
    }

    @Test func aSingleLinkOfAnyKindIsRecognized() {
        for (link, kind) in [("trojan://p@h.example:443", "Trojan"), ("hy2://p@h.example:443", "Hysteria2"), ("happ://add/ss://YWVzLTEyOC1nY206cA==@h.example:1", "Shadowsocks"),
                             ("v2rayng://install-config?url=hysteria2%3A%2F%2Fp%40h.example%3A443", "Hysteria2")] {
            if case .server(let s) = LinkParser.detect(link) { #expect(s.kind == kind && s.outbound != nil) } else { Issue.record("\(link)") }
        }
        if case .invalid = LinkParser.detect("trojan://nothing") {} else { Issue.record("a broken link") }
    }

    /// For the check with real servers on this Mac: the test config of a subscription given in a file.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BZ_LIVE_DIR"] != nil)) func writeLiveConfigs() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["BZ_LIVE_DIR"]!)
        let r = try LinkParser.servers(fromSubscription: try String(contentsOf: dir.appendingPathComponent("subscription.txt"), encoding: .utf8))
        let refused = try ServerCheck.refused(r.outbounds, singBox: Self.singBox, xray: Self.xray)
        var list: [JSONValue] = []
        for (i, server) in r.servers.enumerated() {
            var row: [String: JSONValue] = ["name": .string(server.name)]
            if server.isSupported, refused[server.id] == nil {
                let secrets = MemorySecretStore()
                var d = try SampleData.make(secrets: secrets)
                d.subscriptions = [d.subscriptions[0]]
                d.activeVPNID = d.subscriptions[0].id
                d.subscriptions[0].servers = [server]
                d.subscriptions[0].selection = .server(server.id)
                try secrets.set(d.subscriptions[0].outboundsSecretKey, String(decoding: try JSONValue.object([server.id: r.outbounds[server.id]!]).encoded(), as: UTF8.self))
                let c = try KitExporter(data: d, secrets: secrets).buildService(mode: .vpn, rulesDir: "/tmp", test: true, fileExists: { _ in true })
                try c.singBox.encoded().write(to: dir.appendingPathComponent("\(i)-box.json"))
                if let x = c.xray { try x.encoded().write(to: dir.appendingPathComponent("\(i)-xray.json")) }
            } else { row["reason"] = .string(refused[server.id] ?? server.unsupportedReason ?? "") }
            list.append(.object(row))
        }
        try JSONValue.array(list).encoded().write(to: dir.appendingPathComponent("list.json"))
    }
}
