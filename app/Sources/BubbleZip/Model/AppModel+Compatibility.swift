import Foundation
import BubbleZipCore

/// Coexistence with what is already on the Mac: the check, the fixes the
/// user ticks, importing the kit's connections, and putting things back.
extension AppModel {
    func checkCompatibility() async {
        busy.insert("compat")
        defer { busy.remove("compat") }
        compatibility = filtered(await engine.inspectCompatibility())
    }

    /// After a take-over the kit's files stay (its connections are already
    /// imported), so the kit is reported again only if its updater or `sb` came back.
    func filtered(_ list: [CompatibilityFinding]) -> [CompatibilityFinding] {
        guard data.settings.kitTakenOver == true else { return list }
        return list.filter { f in
            if case .kit(let k) = f.kind { return k.updaterPlist != nil || k.sbCommand != nil }
            return true
        }
    }

    /// Findings that block turning protection on.
    var compatibilityBlockers: [CompatibilityFinding] { compatibility.filter { $0.severity == .blocker } }

    /// Applies the ticked fixes, then checks again. Returns error messages.
    @discardableResult
    func applyFixes(_ findings: [CompatibilityFinding]) async -> [String] {
        busy.insert("compat")
        defer { busy.remove("compat") }
        var errors: [String] = []
        for f in findings {
            do {
                if case .kit(let k) = f.kind { await importKit(k) }
                try await engine.fix(f)
                if case .kit = f.kind { data.settings.kitTakenOver = true }
            } catch {
                errors.append("\(f.title): \(error.localizedDescription)")
            }
        }
        try? await Task.sleep(for: .milliseconds(600))   // let quitting apps go
        compatibility = filtered(await engine.inspectCompatibility())
        await refresh()
        return errors
    }

    /// Adds the kit's proxy, extra proxies and VPN subscription (skips ones already here).
    func importKit(_ k: KitInstall) async {
        func known(_ d: ProxyDraft) -> Bool { data.proxies.contains { $0.host == d.host && $0.port == d.port } }
        var first = data.proxies.isEmpty
        let proxies = [(k.proxyURL, L("Main Proxy"))].compactMap { url, name in url.map { ($0, name) } } + k.extraProxies.map { ($0.url, $0.name) }
        for (url, name) in proxies {
            guard case .proxy(let d) = LinkParser.detect(url), !known(d) else { continue }
            _ = try? addProxy(d, name: name, makeActive: first)
            first = false
        }
        if let sub = k.subscriptionURL {
            let already = data.subscriptions.contains { ((try? secrets.get($0.urlSecretKey)) ?? nil) == sub }
            if !already {
                do {
                    let s = try await addSubscription(link: sub, name: "", interval: .hour1)
                    if let i = data.subscriptions.firstIndex(where: { $0.id == s.id }), data.subscriptions[i].name == "VPN" {
                        data.subscriptions[i].name = "Kit VPN"
                    }
                } catch {
                    lastError = L("The kit's VPN subscription could not be loaded: \(error.localizedDescription)")
                }
            }
        }
    }

    /// The kit's hourly updater, moved aside by the take-over, comes back on uninstall.
    func restoreKitUpdater() {
        let plist = NSHomeDirectory() + "/Library/LaunchAgents/\(KitPaths.kitUpdaterLabel).plist"
        let disabled = plist + ".disabled-by-bubblezip"
        guard !isSandbox, FileManager.default.fileExists(atPath: disabled), !FileManager.default.fileExists(atPath: plist) else { return }
        try? FileManager.default.moveItem(atPath: disabled, toPath: plist)
    }

    /// Home issues from the last check (what can start later: another VPN, sing-box, a proxy, a busy port).
    var compatibilityIssues: [Issue] {
        compatibility.compactMap { f in
            switch f.kind {
            case .foreignSingBox, .systemVPN, .vpnApp, .foreignTunnel, .systemProxy, .portBusy:
                return Issue(id: "compat-\(f.id)", severity: f.severity == .blocker ? .danger : .warning,
                             title: f.title, message: f.message, actionTitle: f.fixTitle == nil ? nil : L("Review…"),
                             action: .reviewCompatibility)
            case .tailscale:
                return Issue(id: "note-tailscale", severity: .info, title: f.title, message: f.message, canDismiss: true)
            default:
                return nil
            }
        }
    }
}
