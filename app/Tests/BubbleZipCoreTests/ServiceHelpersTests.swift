import Foundation
import Testing
@testable import BubbleZipCore

@Suite struct ShellTests {
    @Test func theReasonOfAFailureIsKept() {
        let r = Shell.run("/bin/sh", ["-c", "echo shown; printf '\\033[31mFATAL\\033[0m[0000] unknown outbound\\n' >&2; exit 3"])
        #expect(r.status == 3)
        #expect(r.output == "shown\n")
        #expect(r.reason == "FATAL[0000] unknown outbound")
        #expect(Shell.run("/bin/sh", ["-c", "echo only this; exit 1"]).reason == "only this")
    }

    /// More than a pipe holds, on both sides.
    @Test(.timeLimit(.minutes(1))) func longOutputDoesNotHang() {
        let r = Shell.run("/bin/sh", ["-c", "head -c 300000 /dev/zero >&2; head -c 300000 /dev/zero"])
        #expect(r.output.utf8.count == 300_000)
        #expect(r.error.utf8.count == 300_000)
    }
}

@Suite struct ServiceProcessTests {
    /// A program of the system as it is: running a copy of one upsets the security checks of macOS.
    @Test func aProgramIsFoundByItsPath() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["20"]
        try p.run()
        #expect(ServiceProcess.pids(path: "/bin/sleep").contains(p.processIdentifier))
        #expect(!ServiceProcess.pids(path: "/nowhere/sleep").contains(p.processIdentifier))
        p.terminate()
        p.waitUntilExit()
        #expect(!ServiceProcess.pids(path: "/bin/sleep").contains(p.processIdentifier))
    }
}

@Suite struct TrafficMemoryTests {
    private func connection(_ id: String, _ bytes: Int, _ outbound: String = "vpn-auto", app: String = "/A/Safari") -> JSONValue {
        ["id": .string(id), "upload": 0, "download": JSONValue(bytes), "chains": ["server", .string(outbound)],
         "metadata": ["processPath": .string(app)]]
    }

    @Test func closedConnectionsStayInTheTotalOnly() {
        var m = TrafficMemory()
        _ = m.update([connection("a", 100), connection("b", 10, "direct", app: "/B/curl")])
        #expect(m.update([connection("a", 150)]).bytes == ["vpn-auto": 150, "direct": 10])
        #expect(m.openCount == 1)
        let last = m.update([connection("c", 1)])
        #expect(last.bytes == ["vpn-auto": 151, "direct": 10])
        #expect(last.apps == ["vpn-auto": ["Safari"], "direct": ["curl"]])
        _ = m.update([])
        #expect(m.openCount == 0)
        #expect(m.update([]).bytes == ["vpn-auto": 151, "direct": 10])
    }
}

@Suite struct HelperTurnTests {
    /// “Off” during a start: the start gives up its waiting, finishes, and only then off runs.
    @Test(.timeLimit(.minutes(1))) func offWaitsForTheStepButNotForItsPolling() async {
        let turn = HelperTurn()
        let log = Log()
        let started = DispatchSemaphore(value: 0)
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await Self.thread {
                    turn.take {
                        log.add("start")
                        started.signal()
                        for _ in 0..<1000 where !turn.offIsWaiting { Thread.sleep(forTimeInterval: 0.01) }
                        log.add("started")
                    }
                }
            }
            group.addTask {
                await Self.thread {
                    started.wait()
                    turn.take(off: true) { log.add("off") }
                }
            }
        }
        #expect(log.lines == ["start", "started", "off"])
        #expect(!turn.offIsWaiting)
    }

    private static func thread(_ body: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { c in Thread.detachNewThread { body(); c.resume() } }
    }

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        var lines: [String] { lock.withLock { list } }
        func add(_ s: String) { lock.withLock { list.append(s) } }
    }
}

@Suite struct MalformedLinkTests {
    /// Decided by the parser and not by the words of the message, which are translated.
    @Test func brokenLinksAreMarked() {
        for link in ["vless://nohost", "vless://@example.com:443", "vless://11111111-1111-4111-8111-111111111111@example.com"] {
            #expect(LinkParser.parseVLESS(link).isMalformed)
        }
        let unsupported = LinkParser.parseVLESS("vless://11111111-1111-4111-8111-111111111111@example.com:443?type=quic")
        #expect(unsupported.outbound == nil && !unsupported.isMalformed)
    }
}
