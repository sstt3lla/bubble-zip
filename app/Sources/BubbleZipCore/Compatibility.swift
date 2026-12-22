import Foundation

/// Something already on the Mac that would clash with Bubble Zip, found by
/// the compatibility check (Setup Assistant and Home). Nothing is changed
/// without the user ticking the fix.
public struct CompatibilityFinding: Identifiable, Equatable, Sendable {
    public enum Severity: String, Sendable { case blocker, fixable, info }

    public enum Kind: Equatable, Sendable {
        /// The kit installed by its own scripts (service, secrets, hourly updater, `sb`).
        case kit(KitInstall)
        /// Another sing-box: a launchd job (`label`, `system` = daemon) and/or running processes.
        case foreignSingBox(label: String?, system: Bool, pids: [Int32])
        /// A VPN configured in System Settings that is connected.
        case systemVPN(name: String)
        /// A VPN or proxy app that is running.
        case vpnApp(name: String, pid: Int32)
        /// A tunnel interface with an address that is not ours.
        case foreignTunnel(interface: String)
        /// System proxy settings left by another app.
        case systemProxy(summary: String)
        case portBusy(port: Int, owner: String?, pid: Int32?)
        case networkFilter(name: String)
        case routerDNS(servers: [String])
        case tailscale
    }

    public var kind: Kind
    public var severity: Severity
    public var title: String
    public var message: String
    /// The checkbox label; nil when there is nothing the app can do.
    public var fixTitle: String?
    /// Whether uninstalling Bubble Zip puts it back.
    public var revertedOnUninstall: Bool

    public var id: String {
        switch kind {
        case .kit: "kit"
        case .foreignSingBox(let l, _, _): "singbox-\(l ?? "process")"
        case .systemVPN(let n): "nc-\(n)"
        case .vpnApp(let n, _): "app-\(n)"
        case .foreignTunnel(let i): "tun-\(i)"
        case .systemProxy: "proxy"
        case .portBusy(let p, _, _): "port-\(p)"
        case .networkFilter(let n): "filter-\(n)"
        case .routerDNS: "dns"
        case .tailscale: "tailscale"
        }
    }
}

/// What the kit's own installation left on this Mac.
public struct KitInstall: Equatable, Sendable {
    public var serviceInstalledByKit: Bool
    public var secretsDirectory: String?
    public var proxyURL: String?
    public var subscriptionURL: String?
    /// Extra SOCKS5 proxies from sing-box-proxies.json (proxy-ru, proxy-alt).
    public var extraProxies: [(name: String, url: String)]
    public var updaterPlist: String?
    public var sbCommand: String?

    public init(serviceInstalledByKit: Bool = false, secretsDirectory: String? = nil, proxyURL: String? = nil,
                subscriptionURL: String? = nil, extraProxies: [(name: String, url: String)] = [],
                updaterPlist: String? = nil, sbCommand: String? = nil) {
        self.serviceInstalledByKit = serviceInstalledByKit; self.secretsDirectory = secretsDirectory
        self.proxyURL = proxyURL; self.subscriptionURL = subscriptionURL; self.extraProxies = extraProxies
        self.updaterPlist = updaterPlist; self.sbCommand = sbCommand
    }

    public static func == (a: KitInstall, b: KitInstall) -> Bool {
        a.serviceInstalledByKit == b.serviceInstalledByKit && a.secretsDirectory == b.secretsDirectory
            && a.proxyURL == b.proxyURL && a.subscriptionURL == b.subscriptionURL
            && a.extraProxies.map(\.url) == b.extraProxies.map(\.url) && a.updaterPlist == b.updaterPlist
            && a.sbCommand == b.sbCommand
    }

    public var hasConnections: Bool { proxyURL != nil || subscriptionURL != nil || !extraProxies.isEmpty }
}

/// Parsers for the system tools the check reads. Pure functions, unit-tested.
public enum CompatibilityParsers {
    /// VPN or proxy apps by process name (case-insensitive). Tailscale is compatible and listed apart.
    public static let knownVPNApps: [String] = [
        "Clash Verge", "clash-verge", "verge-mihomo", "ClashX", "ClashX Pro", "ClashX Meta", "mihomo", "clash", "clash-meta",
        "V2rayU", "V2Box", "v2ray", "xray", "Happ", "Hiddify", "HiddifyCli", "Shadowrocket", "Stash", "Surge",
        "NekoRay", "nekobox", "Throne", "FoXray", "Streisand", "Outline", "Outline Client", "WireGuard", "Tunnelblick",
        "OpenVPN Connect", "NordVPN", "ExpressVPN", "ProtonVPN", "Proton VPN", "Surfshark", "AmneziaVPN", "Windscribe",
        "Mullvad VPN", "AdGuard", "AdGuard VPN", "Cloudflare WARP", "Psiphon", "Lantern", "Karing", "ProxyBridge",
        "hysteria", "tun2socks", "Hiddify Next", "sing-box-app", "SFM",
    ]

    /// `ps -axo pid=,comm=` → (pid, executable path).
    public static func processes(_ out: String) -> [(pid: Int32, path: String)] {
        out.split(whereSeparator: \.isNewline).compactMap { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard let sp = t.firstIndex(of: " "), let pid = Int32(t[..<sp]) else { return nil }
            return (pid, t[t.index(after: sp)...].trimmingCharacters(in: .whitespaces))
        }
    }

    /// Running VPN/proxy apps among the processes (one entry per name). `ownPaths` are Bubble Zip's own copies (its Xray).
    public static func vpnApps(_ procs: [(pid: Int32, path: String)], ownPaths: [String] = []) -> [(name: String, pid: Int32)] {
        let known = Dictionary(knownVPNApps.map { ($0.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<String>()
        var out: [(String, Int32)] = []
        for p in procs where !ownPaths.contains(p.path) {
            let base = (p.path as NSString).lastPathComponent
            guard let name = known[base.lowercased()], seen.insert(name).inserted else { continue }
            out.append((name, p.pid))
        }
        return out
    }

    /// sing-box processes that are not the service's root copy.
    public static func foreignSingBoxPIDs(_ procs: [(pid: Int32, path: String)], ownPaths: [String]) -> [Int32] {
        procs.filter { ($0.path as NSString).lastPathComponent == "sing-box" && !ownPaths.contains($0.path) }.map(\.pid)
    }

    /// 100.64.0.0/10, the addresses Tailscale gives out. Other 100.x addresses are ordinary ones.
    static func isTailscaleRange(_ ip: String) -> Bool {
        let p = ip.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard p.count == 4, !p.contains(nil), p[0] == 100, let b = p[1] else { return false }
        return (64...127).contains(b)
    }

    /// `scutil --nc list` → names of connected VPN configurations. Tailscale is compatible and reported apart.
    public static func connectedVPNs(_ out: String) -> [String] {
        out.split(whereSeparator: \.isNewline).compactMap { line in
            guard line.contains("(Connected)"), !line.localizedCaseInsensitiveContains("tailscale"), let a = line.firstIndex(of: "\""),
                  let b = line[line.index(after: a)...].firstIndex(of: "\"") else { return nil }
            return String(line[line.index(after: a)..<b])
        }
    }

    /// `systemextensionsctl list` → enabled network extensions (name column).
    public static func networkExtensions(_ out: String) -> [String] {
        var inNetwork = false
        var names: [String] = []
        for raw in out.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            if line.hasPrefix("---") { inNetwork = line.contains("network_extension"); continue }
            guard inNetwork, line.contains("[activated enabled]") else { continue }
            let cols = line.split(separator: "\t").map { $0.trimmingCharacters(in: .whitespaces) }
            // enabled, active, teamID, bundleID (version), name, [state]
            if cols.count >= 5 { names.append(cols[4]) }
        }
        return names
    }

    /// `State:/Network/Global/Proxies` → "HTTP 127.0.0.1:7890, SOCKS 127.0.0.1:7891", or nil when none is on.
    public static func systemProxy(_ d: [String: Any]) -> String? {
        func on(_ k: String) -> Bool { (d["\(k)Enable"] as? Int ?? (d["\(k)Enable"] as? Bool == true ? 1 : 0)) == 1 }
        var parts: [String] = []
        for (key, title) in [("HTTP", "HTTP"), ("HTTPS", "HTTPS"), ("SOCKS", "SOCKS")] where on(key) {
            let host = d["\(key)Proxy"] as? String ?? "?"
            let port = (d["\(key)Port"] as? Int).map { ":\($0)" } ?? ""
            parts.append("\(title) \(host)\(port)")
        }
        if on("ProxyAutoConfig") { parts.append("automatic proxy (PAC)") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// `lsof -nP -iTCP:<port> -sTCP:LISTEN -Fpc` → (command, pid).
    public static func lsofOwner(_ out: String) -> (command: String, pid: Int32)? {
        var pid: Int32?
        var cmd: String?
        for line in out.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("p") { pid = Int32(line.dropFirst()) }
            if line.hasPrefix("c") { cmd = String(line.dropFirst()) }
            if let pid, let cmd { return (cmd, pid) }
        }
        return nil
    }

    /// The kit's files under a home folder and in the system.
    public static func kitInstall(home: String, serviceInstalled: Bool, serviceIsOurs: Bool,
                                  read: (String) -> String? = { try? String(contentsOfFile: $0, encoding: .utf8) },
                                  exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                                  symlinkTarget: (String) -> String? = { try? FileManager.default.destinationOfSymbolicLink(atPath: $0) })
        -> KitInstall? {
        let dir = home + "/.secrets/common"
        func firstLine(_ p: String) -> String? {
            read(p)?.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        }
        var k = KitInstall()
        k.serviceInstalledByKit = serviceInstalled && !serviceIsOurs
        if exists(dir) { k.secretsDirectory = dir }
        k.proxyURL = firstLine(dir + "/socks-proxy-url.txt")
        k.subscriptionURL = firstLine(dir + "/vless-subscription-url.txt")
        if let text = read(dir + "/sing-box-proxies.json"),
           let obj = try? JSONValue.parse(Data(text.utf8)).objectValue {
            for (tag, title) in [("proxy-ru", "RU Proxy"), ("proxy-alt", "Alt Proxy")] {
                guard let p = obj[tag], p["enabled"]?.boolValue == true, p["type"]?.stringValue == "socks",
                      let host = p["server"]?.stringValue, let port = p["server_port"]?.intValue else { continue }
                var auth = ""
                if let u = p["username"]?.stringValue {
                    auth = u + ":" + (p["password"]?.stringValue ?? "") + "@"
                }
                k.extraProxies.append((title, "socks5://\(auth)\(host):\(port)"))
            }
        }
        let updater = home + "/Library/LaunchAgents/\(KitPaths.label).vless-refresh.plist"
        if exists(updater) { k.updaterPlist = updater }
        if let target = symlinkTarget("/usr/local/bin/sb"), target.hasSuffix("/scripts/sb") { k.sbCommand = "/usr/local/bin/sb" }
        let found = k.serviceInstalledByKit || k.hasConnections || k.updaterPlist != nil || k.sbCommand != nil
        return found ? k : nil
    }
}

/// Builds the user-facing findings from what was detected.
public enum CompatibilityReport {
    public static func findings(kit: KitInstall?, foreignSingBox: (label: String?, system: Bool, pids: [Int32])?,
                                systemVPNs: [String], vpnApps: [(name: String, pid: Int32)], foreignTunnels: [String],
                                proxy: String?, busyPorts: [(port: Int, owner: String?, pid: Int32?)],
                                filters: [String], routerDNS: [String]?, tailscale: Bool) -> [CompatibilityFinding] {
        var out: [CompatibilityFinding] = []
        if let k = kit {
            var what: [String] = []
            if k.hasConnections { what.append(L("import its proxy and VPN subscription")) }
            if k.updaterPlist != nil { what.append(L("stop its hourly subscription updater")) }
            if k.sbCommand != nil { what.append(L("move the `sb` command aside (sb reload would overwrite Bubble Zip’s settings)")) }
            if k.serviceInstalledByKit { what.append(L("take over its service and update sing-box")) }
            out.append(CompatibilityFinding(
                kind: .kit(k), severity: .fixable, title: L("Bubble Zip kit found"),
                message: L("The kit was installed with its scripts. Bubble Zip will ") + (what.isEmpty ? L("take it over.") : what.joined(separator: ", ") + "."),
                fixTitle: L("Take over the kit"), revertedOnUninstall: true))
        }
        if let s = foreignSingBox {
            let what = s.label.map { L("the service \($0)") } ?? L("another sing-box (processes: \(s.pids.count))")
            out.append(CompatibilityFinding(
                kind: .foreignSingBox(label: s.label, system: s.system, pids: s.pids), severity: .blocker,
                title: L("Another sing-box is running"),
                message: L("\(what.capitalizedFirst) would fight Bubble Zip for the traffic. Bubble Zip ships its own sing-box."),
                fixTitle: L("Stop it"), revertedOnUninstall: false))
        }
        for name in systemVPNs {
            out.append(CompatibilityFinding(kind: .systemVPN(name: name), severity: .fixable, title: L("VPN “\(name)” is connected"),
                                            message: L("Two VPNs at once break routing."), fixTitle: L("Disconnect it"), revertedOnUninstall: false))
        }
        for app in vpnApps {
            out.append(CompatibilityFinding(kind: .vpnApp(name: app.name, pid: app.pid), severity: .fixable,
                                            title: L("\(app.name) is running"),
                                            message: L("Another VPN or proxy app breaks routing while Bubble Zip is on. You can open it again later, with Bubble Zip paused."),
                                            fixTitle: L("Quit \(app.name)"), revertedOnUninstall: false))
        }
        if vpnApps.isEmpty {
            for iface in foreignTunnels {
                out.append(CompatibilityFinding(kind: .foreignTunnel(interface: iface), severity: .fixable,
                                                title: L("Another VPN is active (\(iface))"),
                                                message: L("Turn it off in its app before turning Bubble Zip on."), fixTitle: nil, revertedOnUninstall: false))
            }
        }
        if let p = proxy {
            out.append(CompatibilityFinding(kind: .systemProxy(summary: p), severity: .fixable, title: L("A system proxy is set"),
                                            message: L("\(p). Left by another app, it stops sites from opening once that app quits. Bubble Zip does not need it."),
                                            fixTitle: L("Turn it off"), revertedOnUninstall: true))
        }
        for b in busyPorts {
            out.append(CompatibilityFinding(kind: .portBusy(port: b.port, owner: b.owner, pid: b.pid), severity: .blocker,
                                            title: L("Port \(b.port) is busy"),
                                            message: L("\(b.owner ?? L("Another program")) uses 127.0.0.1:\(b.port), which Bubble Zip needs."),
                                            fixTitle: b.pid != nil && b.owner != nil ? L("Quit \(b.owner!)") : nil, revertedOnUninstall: false))
        }
        for f in filters {
            out.append(CompatibilityFinding(kind: .networkFilter(name: f), severity: .info, title: L("\(f) filters network traffic"),
                                            message: L("Network filters can block sing-box. If sites do not open with Bubble Zip on, allow sing-box in it or turn it off."),
                                            fixTitle: nil, revertedOnUninstall: false))
        }
        if let dns = routerDNS {
            out.append(CompatibilityFinding(kind: .routerDNS(servers: dns), severity: .fixable, title: L("DNS comes from your router"),
                                            message: L("Leak Protection closes the router’s DNS (\(dns.joined(separator: ", "))). Bubble Zip sets 1.1.1.1 and puts your DNS back if you uninstall it."),
                                            fixTitle: L("Use 1.1.1.1"), revertedOnUninstall: true))
        }
        if tailscale {
            out.append(CompatibilityFinding(kind: .tailscale, severity: .info, title: L("Tailscale is running, this is fine"),
                                            message: L("It does not get in the way. Only your own Tailscale devices are reached directly. Nothing to do."), fixTitle: nil, revertedOnUninstall: false))
        }
        return out
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
