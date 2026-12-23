import Foundation
import Testing
@testable import BubbleZipCore

@MainActor
final class FakeHost: AgentHost {
    var data: AppData
    let secrets: MemorySecretStore
    var permission: AgentPermission = .rules
    var activity: [AgentActivity] = []
    var live: [LiveConnection] = []
    var logLines: [String] = []

    init() throws {
        secrets = MemorySecretStore()
        data = try SampleData.make(secrets: secrets)
    }

    var agentData: AppData { data }
    var agentPermission: AgentPermission { permission }
    func agentStatus() -> AgentStatusInfo {
        AgentStatusInfo(status: "connected", title: "Connected", subtitle: "Traffic goes through your rules.", issues: [],
                        serviceInstalled: true, serviceRunning: true, leakProtectionOn: true, appVersion: "2.0.1", sandbox: true)
    }
    func agentLatency(_ key: String) -> Int? { 46 }
    func agentCurrentServer() -> String? { data.activeVPN?.supportedServers.first?.id }
    func agentTraffic() -> TrafficSnapshot { TrafficSnapshot() }
    func agentLiveConnections() async -> [LiveConnection] { live }
    func agentLog(lines: Int) async throws -> [String] { logLines }
    func agentRedactor() -> Redactor { Redactor.make(data: data, secrets: secrets) }
    func agentApplyRouting(_ routing: RoutingSettings, tool: String, summary: String) async {
        activity.append(AgentActivity(tool: tool, summary: summary, routingBefore: data.routing))
        data.routing = routing
    }
    var request: AgentChangeRequest?
    var agentChangeRequest: AgentChangeRequest? { request }
    func agentRequestChange(_ r: AgentChangeRequest) async -> AgentChangeRequest { request = r; return r }
    func agentTestProxy(_ id: UUID) async -> Int? { 46 }
    func agentRecord(tool: String, summary: String) { activity.append(AgentActivity(tool: tool, summary: summary)) }

    /// Every secret value this fake Mac holds.
    var allSecrets: [String] {
        var out: [String] = ["sandbox-password", "sandbox-token", "lumen.example", "00000000-0000-4000-8000-000000000000",
                             "SANDBOXpublicKEYsandboxPUBLICkeySANDBOXpk", "203.0.113.2"]
        for p in data.proxies { out.append(p.host); if let u = p.username { out.append(u) } }
        return out
    }
}

@MainActor
@Suite struct AgentServiceTests {
    func call(_ s: AgentService, _ name: String, _ args: JSONValue = [:]) async -> JSONValue {
        await s.handle(["method": "call", "params": ["name": .string(name), "arguments": args]])
    }

    func text(_ v: JSONValue) -> String { String(decoding: (try? v.encoded()) ?? Data(), as: UTF8.self) }

    @Test func readToolsNeverLeakSecrets() async throws {
        let host = try FakeHost()
        host.live = [LiveConnection(process: "curl", host: host.data.proxies[0].host, destinationIP: host.data.proxies[0].host,
                                    port: 1080, rule: "final", chain: ["direct"])]
        host.logLines = ["socks5://alex:sandbox-password@185.143.0.12:1080 connected",
                         "fetch https://lumen.example/sub/sandbox-token",
                         "vless://00000000-0000-4000-8000-000000000000@203.0.113.2:443?pbk=SANDBOXpublicKEYsandboxPUBLICkeySANDBOXpk#NL"]
        let s = AgentService(host: host)
        for tool in ["get_status", "list_connections", "get_rules", "get_traffic", "get_live_connections", "get_log", "get_guide"] {
            let out = await call(s, tool)
            #expect(out["ok"] == true, "\(tool): \(text(out))")
            let t = text(out)
            for secret in host.allSecrets { #expect(!t.contains(secret), "\(tool) leaked \(secret)") }
        }
        let desc = await s.handle(["method": "describe"])
        #expect((desc["result"]?["tools"]?.arrayValue?.count ?? 0) == AgentTools.all.count)
    }

    @Test func rulesEditing() async throws {
        let host = try FakeHost()
        let s = AgentService(host: host)
        let created = await call(s, "create_rule_set", ["name": "Streaming", "position": 1])
        #expect(created["ok"] == true)
        let set = host.data.routing.ruleSets[0]
        #expect(set.name == "Streaming")
        let added = await call(s, "add_rule", ["rule_set_id": .string(set.id.uuidString), "name": "Spotify",
                                               "match": "app", "values": ["Spotify", "Spotify Helper"], "route": "direct"])
        #expect(added["ok"] == true, "\(text(added))")
        let rule = host.data.routing.ruleSets[0].rules[0]
        #expect(rule.values == ["Spotify", "Spotify Helper"] && rule.route == .direct)
        let bad = await call(s, "add_rule", ["rule_set_id": .string(set.id.uuidString), "match": "ip", "values": ["not-an-ip"], "route": "vpn"])
        #expect(bad["ok"] == false)
        let upd = await call(s, "update_rule", ["rule_id": .string(rule.id.uuidString), "route": "proxy", "enabled": false])
        #expect(upd["ok"] == true)
        #expect(host.data.routing.ruleSets[0].rules[0].route == .proxy && !host.data.routing.ruleSets[0].rules[0].isEnabled)
        // Presets cannot get rules.
        let preset = host.data.routing.ruleSets.first { $0.remote != nil }!
        let intoPreset = await call(s, "add_rule", ["rule_set_id": .string(preset.id.uuidString), "match": "website", "values": ["x.com"], "route": "vpn"])
        #expect(intoPreset["ok"] == false)
        #expect(host.activity.count == 3)
        #expect(host.activity.allSatisfy { $0.routingBefore != nil })
        let del = await call(s, "delete_rule_set", ["rule_set_id": .string(set.id.uuidString)])
        #expect(del["ok"] == true)
        #expect(!host.data.routing.ruleSets.contains { $0.id == set.id })
    }

    @Test func permissionsAreEnforced() async throws {
        let host = try FakeHost()
        let s = AgentService(host: host)
        host.permission = .readOnly
        let rule = await call(s, "create_rule_set", ["name": "X"])
        #expect(rule["ok"] == false)
        let ask = await call(s, "request_change", ["action": "set_mode", "mode": "off", "reason": "test"])
        #expect(ask["ok"] == false)
    }

    /// Agents never switch protection: the old tools are gone and a request only waits for the user.
    @Test func protectionChangesNeedTheUser() async throws {
        let host = try FakeHost()
        let s = AgentService(host: host)
        for old in ["set_mode", "pause", "resume", "use_proxy", "use_vpn", "select_server"] {
            let r = await call(s, old, ["mode": "off", "duration": "1h"])
            #expect(r["ok"] == false)
        }
        let modeBefore = host.data.mode
        let noReason = await call(s, "request_change", ["action": "set_mode", "mode": "vpn"])
        #expect(noReason["ok"] == false)
        let ask = await call(s, "request_change", ["action": "set_mode", "mode": "vpn", "reason": "Telegram needs the VPN"])
        #expect(ask["ok"] == true)
        #expect(ask["result"]?["status"] == "pending")
        #expect(host.data.mode == modeBefore)
        #expect(host.request?.mode == .vpn)
        let st = await call(s, "get_status")
        #expect(st["result"]?["change_request"]?["status"] == "pending")
        #expect(st["result"]?["agent_can_change_protection"] == false)
        // Old saved permission value still reads.
        let legacy = try JSONDecoder().decode([AgentPermission].self, from: Data(#"["rulesAndModes"]"#.utf8))
        #expect(legacy == [.rules])
    }

    /// Rule edits work when protection is off and say when they will apply.
    @Test func rulesWorkInAnyMode() async throws {
        let host = try FakeHost()
        host.data.mode = .proxy
        let s = AgentService(host: host)
        let r = await call(s, "create_rule_set", ["name": "Work"])
        #expect(r["ok"] == true)
        #expect(r["result"]?["note"]?.stringValue?.contains("Mixed") == true)
        #expect(host.data.mode == .proxy)
    }

    @Test func explainRoute() async throws {
        let host = try FakeHost()
        let s = AgentService(host: host)
        let tg = await call(s, "explain_route", ["process": "Telegram"])
        #expect(tg["result"]?["route"] == "vpn")
        let ssh = await call(s, "explain_route", ["domain": "github.com", "port": 22])
        #expect(ssh["result"]?["route"] == "vpn")
        let lan = await call(s, "explain_route", ["ip": "192.168.1.10"])
        #expect(lan["result"]?["route"] == "direct")
        let ai = await call(s, "explain_route", ["domain": "api.openai.com"])
        #expect(ai["result"]?["route"] == "proxy")
        #expect((ai["result"]?["earlier_rules_that_may_match"]?.arrayValue?.count ?? 0) > 0)
        let tgIP = await call(s, "explain_route", ["ip": "149.154.167.51"])
        #expect(tgIP["result"]?["route"] == "vpn")
    }
}

@Suite struct RedactorTests {
    @Test func patternsWithoutKnownValues() {
        let r = Redactor()
        let out = r.redact("""
        socks5://bob:hunter2@10.0.0.1:1080 then vless://abc@host:443?x=1 and "password": "p@ss" \
        Authorization: Bearer abc.def.ghi 3f2b1c4d-1111-4222-8333-444455556666 \
        https://sub.example/api/v1/client/AbCdEfGhIjKlMnOpQrStUvWxYz123456 ?token=zzz
        """)
        for leak in ["hunter2", "bob:", "vless://abc", "p@ss", "abc.def.ghi", "3f2b1c4d-1111", "AbCdEfGhIjKlMnOpQrStUvWxYz123456", "=zzz"] {
            #expect(!out.contains(leak), "\(leak) in \(out)")
        }
    }
}

@Suite struct ValidationTests {
    @Test func values() {
        #expect(RuleValidation.isValid("example.com", kind: .website))
        #expect(RuleValidation.isValid("geosite:openai", kind: .website))
        #expect(!RuleValidation.isValid("not a domain", kind: .website))
        #expect(RuleValidation.isValid("149.154.160.0/20", kind: .ip))
        #expect(RuleValidation.isValid("2001:db8::/32", kind: .ip))
        #expect(!RuleValidation.isValid("10.0.0.0/40", kind: .ip))
        #expect(RuleValidation.isValid("22", kind: .port))
        #expect(!RuleValidation.isValid("70000", kind: .port))
        #expect(RouteExplainer.ip("149.154.167.51", inCIDR: "149.154.160.0/20"))
        #expect(!RouteExplainer.ip("149.154.180.1", inCIDR: "149.154.160.0/20"))
        #expect(RouteExplainer.ip("2001:db8::1", inCIDR: "2001:db8::/32"))
    }
}

@Suite struct TransportTests {
    @Test func socketRoundTrip() async throws {
        let path = "/tmp/bz-test-\(UUID().uuidString.prefix(8)).sock"
        let server = AgentSocketServer(path: path) { req in ["echo": req["method"] ?? .null] }
        try server.start()
        defer { server.stop() }
        let perms = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber
        #expect(perms?.intValue == 0o600)
        let client = AgentSocketClient(path: path)
        let a = try client.send(["method": "describe"])
        let b = try client.send(["method": "call"])
        #expect(a["echo"] == "describe")
        #expect(b["echo"] == "call")
    }

    /// An agent that leaves before the answer must not end the app (SIGPIPE).
    @Test(arguments: [0, 100]) func agentThatLeavesEarly(pause: Int) async throws {
        let path = "/tmp/bz-test-\(UUID().uuidString.prefix(8)).sock"
        let server = AgentSocketServer(path: path) { req in
            try? await Task.sleep(for: .milliseconds(200))
            return ["echo": req["method"] ?? .null]
        }
        try server.start()
        defer { server.stop() }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = try #require(AgentSocket.address(path))
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(connected == 0)
        #expect(AgentSocket.writeAll(Data("{\"method\":\"call\"}\n".utf8), to: fd))
        try await Task.sleep(for: .milliseconds(pause))   // 0: gone before the server accepts it
        close(fd)
        try await Task.sleep(for: .milliseconds(500))
        #expect(try AgentSocketClient(path: path).send(["method": "again"])["echo"] == "again")
    }

    @Test func mcpProtocol() throws {
        var forwarded: [JSONValue] = []
        let mcp = MCPServer(version: "2.0.1") { req in
            forwarded.append(req)
            return ["ok": true, "result": ["mode": "mixed"]]
        }
        let initReply = try JSONValue.parse(Data(mcp.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)!.utf8))
        #expect(initReply["result"]?["protocolVersion"] == "2025-06-18")
        #expect(initReply["result"]?["instructions"]?.stringValue?.contains("Bubble Zip") == true)
        #expect(mcp.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        let list = try JSONValue.parse(Data(mcp.handle(line: #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)!.utf8))
        #expect(list["result"]?["tools"]?.arrayValue?.count == AgentTools.all.count)
        let call = try JSONValue.parse(Data(mcp.handle(line: #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_status","arguments":{}}}"#)!.utf8))
        #expect(call["result"]?["isError"] == false)
        #expect(call["result"]?["structuredContent"]?["mode"] == "mixed")
        #expect(forwarded.first?["params"]?["name"] == "get_status")
        let unknown = try JSONValue.parse(Data(mcp.handle(line: #"{"jsonrpc":"2.0","id":4,"method":"resources/list"}"#)!.utf8))
        #expect(unknown["error"]?["code"] == -32601)
        let failing = MCPServer(version: "1") { _ in throw EngineError.failed("Bubble Zip is not running") }
        let err = try JSONValue.parse(Data(failing.handle(line: #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"get_status"}}"#)!.utf8))
        #expect(err["result"]?["isError"] == true)
    }
}
