import Foundation
import Testing
@testable import BubbleZipCore

@Suite struct CompatibilityParserTests {
    let ps = """
      1 /sbin/launchd
    412 /Applications/Hiddify.app/Contents/MacOS/Hiddify
    413 /opt/homebrew/opt/sing-box/bin/sing-box
    500 /usr/local/libexec/singbox/sing-box
    612 /Applications/Telegram.app/Contents/MacOS/Telegram
    700 /Applications/ClashX Meta.app/Contents/MacOS/ClashX Meta
    701 /Applications/Tailscale.app/Contents/MacOS/Tailscale
    """

    @Test func processesAndApps() {
        let procs = CompatibilityParsers.processes(ps)
        #expect(procs.count == 7)
        let apps = CompatibilityParsers.vpnApps(procs).map(\.name)
        #expect(apps == ["Hiddify", "ClashX Meta"])
        let foreign = CompatibilityParsers.foreignSingBoxPIDs(procs, ownPaths: ["/usr/local/libexec/singbox/sing-box"])
        #expect(foreign == [413])
    }

    @Test func ownXrayIsNotAnotherVPN() {
        let own = "/usr/local/libexec/singbox/xray"
        #expect(CompatibilityParsers.vpnApps([(9252, own)], ownPaths: [own]).isEmpty)
        // Someone else's Xray is still reported, with its own pid, next to ours.
        let both = CompatibilityParsers.vpnApps([(9252, own), (77, "/opt/homebrew/bin/xray")], ownPaths: [own])
        #expect(both.map(\.pid) == [77])
    }

    @Test func scutilNC() {
        let out = """
        Available network connection services in the current set (*=enabled):
        * (Disconnected)   2C8C9A0E-0000 PPP --> L2TP       "Home VPN"                       [PPP:L2TP]
        * (Connected)      7F1D2B3C-0000 IPSec               "Work VPN"                       [IPSec]
        * (Connected)      3FC9553B-0000 VPN (io.tailscale.ipn.macsys) "Tailscale"          [VPN:io.tailscale.ipn.macsys]
        """
        #expect(CompatibilityParsers.connectedVPNs(out) == ["Work VPN"])
    }

    @Test func systemExtensions() {
        let out = """
        3 extension(s)
        --- com.apple.system_extension.network_extension
        enabled\tactive\tteamID\tbundleID (version)\tname\t[state]
        *\t*\tMLZF7K7B5R\tat.obdev.littlesnitch.networkextension (6.0/1)\tLittle Snitch Network Extension\t[activated enabled]
        \t\tW5364U7YZB\tio.tailscale.ipn.macsys.network-extension (1.7/1)\tTailscale Network Extension\t[terminated waiting to uninstall on reboot]
        --- com.apple.system_extension.endpoint_security
        *\t*\tXYZ\tcom.example.es (1.0/1)\tSome ES\t[activated enabled]
        """
        #expect(CompatibilityParsers.networkExtensions(out) == ["Little Snitch Network Extension"])
    }

    @Test func proxiesAndPorts() {
        let d: [String: Any] = ["HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 7890, "SOCKSEnable": 0, "ProxyAutoConfigEnable": 1]
        #expect(CompatibilityParsers.systemProxy(d) == "HTTP 127.0.0.1:7890, automatic proxy (PAC)")
        #expect(CompatibilityParsers.systemProxy(["HTTPEnable": 0]) == nil)
        let owner = CompatibilityParsers.lsofOwner("p4444\ncHiddify\nf12\n")
        #expect(owner?.command == "Hiddify" && owner?.pid == 4444)
    }

    @Test func kitDetection() {
        let home = "/Users/test"
        let files: [String: String] = [
            "\(home)/.secrets/common/socks-proxy-url.txt": "socks5://kit:pw@198.51.100.50:1080\n",
            "\(home)/.secrets/common/vless-subscription-url.txt": "https://sub.example/s/abc\n",
            "\(home)/.secrets/common/sing-box-proxies.json": #"{"proxy-ru":{"enabled":true,"type":"socks","server":"198.51.100.60","server_port":1080,"username":"u","password":"p"},"proxy-alt":{"enabled":false,"type":"socks","server":"x","server_port":1}}"#,
        ]
        let existing: Set<String> = ["\(home)/.secrets/common", "\(home)/Library/LaunchAgents/com.local.singbox.vless-refresh.plist"]
        let k = CompatibilityParsers.kitInstall(home: home, serviceInstalled: true, serviceIsOurs: false,
                                                read: { files[$0] }, exists: { existing.contains($0) },
                                                symlinkTarget: { $0 == "/usr/local/bin/sb" ? "/Users/test/kit/scripts/sb" : nil })
        #expect(k?.serviceInstalledByKit == true)
        #expect(k?.proxyURL == "socks5://kit:pw@198.51.100.50:1080")
        #expect(k?.subscriptionURL == "https://sub.example/s/abc")
        #expect(k?.extraProxies.map(\.url) == ["socks5://u:p@198.51.100.60:1080"])
        #expect(k?.updaterPlist != nil && k?.sbCommand == "/usr/local/bin/sb")
        // Our own service and no kit files: nothing to report.
        let none = CompatibilityParsers.kitInstall(home: home, serviceInstalled: true, serviceIsOurs: true,
                                                   read: { _ in nil }, exists: { _ in false }, symlinkTarget: { _ in nil })
        #expect(none == nil)
    }

    @Test func reportSeverities() {
        let f = CompatibilityReport.findings(kit: nil, foreignSingBox: (nil, false, [413]), systemVPNs: ["Work VPN"],
                                            vpnApps: [("Hiddify", 412)], foreignTunnels: ["utun5"], proxy: "HTTP 127.0.0.1:7890",
                                            busyPorts: [(1088, nil, nil)], filters: ["Little Snitch"], routerDNS: ["192.168.1.1"], tailscale: true)
        #expect(f.first { $0.id == "singbox-process" }?.severity == .blocker)
        #expect(f.first { $0.id == "port-1088" }?.fixTitle == nil)   // unknown owner: explain only
        #expect(!f.contains { $0.id == "tun-utun5" })                  // an app explains the tunnel already
        #expect(f.first { $0.id == "proxy" }?.revertedOnUninstall == true)
        #expect(f.first { $0.id == "dns" }?.revertedOnUninstall == true)
        #expect(f.contains { $0.id == "tailscale" && $0.severity == .info })
    }
}

@Suite struct SandboxCompatibilityTests {
    @Test func findFixAndRestore() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bz-compat-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let e = SandboxEngine(directory: dir, delay: .milliseconds(1))
        e.mutate { w in
            w.kitInstalled = true; w.foreignSingBox = true; w.connectedSystemVPN = "Work VPN"; w.runningVPNApp = "Hiddify"
            w.systemProxy = "HTTP 127.0.0.1:7890"; w.busyPort = 1088; w.systemDNS = ["192.168.1.1"]
        }
        var found = await e.inspectCompatibility()
        #expect(Set(found.map(\.id)).isSuperset(of: ["kit", "singbox-homebrew.mxcl.sing-box", "nc-Work VPN", "app-Hiddify", "proxy", "port-1088", "dns"]))
        for f in found where f.fixTitle != nil { try await e.fix(f) }
        found = await e.inspectCompatibility()
        #expect(found.isEmpty)
        #expect(e.load().systemDNS == ["1.1.1.1"])
        // Uninstall puts DNS and the proxy back.
        try await e.uninstall()
        #expect(e.load().systemDNS == ["192.168.1.1"])
        #expect(e.load().systemProxy == "HTTP 127.0.0.1:7890")
    }
}
