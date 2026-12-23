import Foundation
import Testing
@testable import BubbleZipCore

/// Runs the real wall script in a temporary folder with a fake pfctl. In 2.5.0–2.6.2 it
/// failed on every run, launchd repeated it every 5 s and each run dropped all connections.
@Suite struct WallScriptTests {
    /// Remembers in files what pf would: enabled, the anchor in the main rules, its rules.
    static let fakePfctl = #"""
    #!/bin/bash
    cd "$(dirname "$0")"
    echo "$*" >> calls
    case "$*" in
        "-s info") [ -f enabled ] && echo "Status: Enabled for 0 days 00:01:00" || echo "Status: Disabled" ;;
        "-sr") echo 'anchor "com.apple/*" all'; [ -f main ] && echo 'anchor "com.local.singbox" all' ;;
        "-a com.local.singbox -sr") [ -f rules ] && echo "block drop out quick inet all" ;;
        "-E") touch enabled ;;
        "-a com.local.singbox -f "*) touch rules ;;
        "-nf "*) ;;
        "-f "*) [ -f broken ] || touch main ;;
    esac
    exit 0
    """#

    static let reset = "anchor \"com.apple/*\"\nload anchor \"com.apple\" from \"/etc/pf.anchors/com.apple\"\n"
    static let ours = reset + "anchor \"com.local.singbox\"\nload anchor \"com.local.singbox\" from \"/etc/pf.anchors/com.local.singbox\"\n"

    final class Bench {
        let dir: URL
        init(conf: String, state: [String]) throws {
            dir = FileManager.default.temporaryDirectory.appendingPathComponent("wall-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for name in state { try write("", name) }
            try write("rules", "anchor-file")
            try write(conf, "pf.conf")
            try write(WallScriptTests.fakePfctl, "pfctl")
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path + "/pfctl")
            var script = KitPaths.wallScript
            for (from, to) in [("RULES=\"/etc/pf.anchors/com.local.singbox\"", "RULES=\"\(dir.path)/anchor-file\""),
                               ("CONF=\"/etc/pf.conf\"", "CONF=\"\(dir.path)/pf.conf\""),
                               ("PFCTL=\"/sbin/pfctl\"", "PFCTL=\"\(dir.path)/pfctl\""),
                               ("/usr/sbin/chown root:wheel", "/usr/bin/true")] {
                // Never run it with a real path left inside.
                try #require(script.contains(from))
                script = script.replacingOccurrences(of: from, with: to)
            }
            try #require(!script.contains("/sbin/pfctl") && !script.contains("/etc/pf"))
            try write(script, "wall.sh")
        }
        deinit { try? FileManager.default.removeItem(at: dir) }

        func write(_ s: String, _ name: String) throws {
            try s.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        func read(_ name: String) -> String { (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? "" }
        func run() -> Int32 { Shell.run("/bin/bash", [dir.path + "/wall.sh"]).status }
        var calls: [String] { read("calls").split(separator: "\n").map(String.init) }
        var drops: Int { calls.filter { $0 == "-F states" }.count }
    }

    @Test func standingWallDropsNothing() throws {
        let b = try Bench(conf: Self.ours, state: ["enabled", "main", "rules"])
        for _ in 0..<3 { #expect(b.run() == 0) }
        #expect(b.drops == 0)
        #expect(b.read("pf.conf") == Self.ours)
    }

    @Test func bootDropsOldConnectionsOnceAfterTheWallIsUp() throws {
        let b = try Bench(conf: Self.ours, state: ["main"])
        #expect(b.run() == 0)
        #expect(b.calls.last == "-F states")
        #expect(b.run() == 0)
        #expect(b.drops == 1)
    }

    @Test func resetConfigIsRepairedOnce() throws {
        let b = try Bench(conf: Self.reset, state: [])
        #expect(b.run() == 0)
        let repaired = b.read("pf.conf")
        #expect(repaired.hasPrefix(Self.reset))
        #expect(repaired.contains("\nanchor \"com.local.singbox\"\nload anchor \"com.local.singbox\" from "))
        #expect(b.run() == 0)
        #expect(b.read("pf.conf") == repaired)
        #expect(b.drops == 1)
    }

    /// launchd repeats a failed run, so a failed run must not touch connections.
    @Test func failedRunDropsNothing() throws {
        let b = try Bench(conf: Self.ours, state: ["broken"])
        for _ in 0..<3 { #expect(b.run() == 1) }
        #expect(b.drops == 0)
    }
}
