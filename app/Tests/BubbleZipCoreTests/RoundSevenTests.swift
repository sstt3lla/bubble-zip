import Foundation
import Testing
@testable import BubbleZipCore

@Suite struct ClientLinkTests {
    func detect(_ s: String) -> DetectedLink { LinkParser.detect(s) }

    @Test func happLinkUnwrapsToTheSubscription() {
        let expected = URL(string: "https://sub.example.com/abc123")!
        #expect(detect("happ://add/https://sub.example.com/abc123") == .subscription(expected))
        #expect(detect("HAPP://add/https://sub.example.com/abc123") == .subscription(expected))
        #expect(detect("v2raytun://import/https://sub.example.com/abc123") == .subscription(expected))
        #expect(detect("clash://install-config?url=https%3A%2F%2Fsub.example.com%2Fabc123") == .subscription(expected))
        #expect(detect("sing-box://import-remote-profile?url=https%3A%2F%2Fsub.example.com%2Fabc123#Name") == .subscription(expected))
        #expect(detect("hiddify://import/https%3A%2F%2Fsub.example.com%2Fabc123") == .subscription(expected))
    }

    @Test func wrappedVlessIsStillVless() {
        if case .server = detect("happ://add/vless://11111111-1111-1111-1111-111111111111@example.com:443?security=tls#x") {} else {
            Issue.record("expected a vless server")
        }
    }

    @Test func encryptedHappLinkIsExplained() {
        guard case .invalid(let why) = detect("happ://crypt3/AbCdEf==") else { Issue.record("expected invalid"); return }
        #expect(why.contains("encrypted Happ link"))
        #expect(why.contains("https://"))
        if case .invalid = detect("happ://crypt4/xyz") {} else { Issue.record("crypt4 too") }
    }

    @Test func plainSubscriptionIsUntouched() {
        #expect(detect("https://sub.example.com/abc123") == .subscription(URL(string: "https://sub.example.com/abc123")!))
        if case .invalid = detect("happ-unknown://x") {} else { Issue.record("unknown scheme stays unsupported") }
    }

    @Test func otherProtocolsAreNamed() {
        let body = "tuic://a:b@example.com:443\nanytls://pass@example.com:443#x\n"
        #expect(throws: LinkError.otherProtocols(["tuic", "anytls"])) { try LinkParser.subscriptionLinks(from: body) }
        let b64 = Data(body.utf8).base64EncodedString()
        #expect(throws: LinkError.otherProtocols(["tuic", "anytls"])) { try LinkParser.subscriptionLinks(from: b64) }
        #expect(throws: LinkError.noServers) { try LinkParser.subscriptionLinks(from: "garbage") }
    }
}

@Suite struct PortCheckTests {
    /// A port nobody listens on is free, even right after connections to it were closed
    /// (the old bind test called that "busy": TIME_WAIT).
    @Test func listeningIsDetectedByAConnect() throws {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        #expect(s >= 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        #expect(bound == 0)
        #expect(listen(s, 4) == 0)
        var out = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &out) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
        let port = Int(UInt16(bigEndian: out.sin_port))
        #expect(SystemEngine.isListening(port))
        close(s)
        #expect(!SystemEngine.isListening(port))
    }
}

@Suite struct LogAndScoreSandboxTests {
    func engine() -> SandboxEngine {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bz-r7-\(UUID().uuidString)")
        return SandboxEngine(directory: dir, delay: .milliseconds(1))
    }

    @Test func clearLogEmptiesIt() async throws {
        let e = engine()
        #expect((await e.logSize() ?? 0) > 0)
        try await e.clearLog()
        #expect(await e.logSize() == 0)
        let lines = try await e.log(lines: 50)
        #expect(!lines.contains { $0.contains("outbound/") })
    }

    @Test func scoreWorksWithProtectionOffThroughAnOfflineProbe() async throws {
        let e = engine()
        // Not installed or running: a plain probe fails…
        await #expect(throws: (any Error).self) { try await e.probe(IPPassport.selfLookup, via: .proxy) }
        // …and goes through once the throwaway instance is up.
        try await e.beginOfflineProbe(config: Data())
        let answer = try await e.probe(IPPassport.selfLookup, via: .proxy)
        #expect(IPPassport.exitIP(from: answer) != nil)
        await e.endOfflineProbe()
        await #expect(throws: (any Error).self) { try await e.probe(IPPassport.selfLookup, via: .proxy) }
    }
}
