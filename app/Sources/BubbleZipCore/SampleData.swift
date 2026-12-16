import Foundation

/// Starter content. `defaultRuleSets` is what a new user gets (the kit's own
/// rules); `make` builds the full demo that matches the Figma mockups and is
/// used only by the sandbox and the tests.
public enum SampleData {
    /// The kit's routes.json, as rule sets: Messengers, Work, Russian sites, Ads.
    public static func defaultRuleSets() -> [RuleSet] {
        [
            RuleSet(name: "Messengers", rules: [
                Rule(name: "Telegram", kind: .app, values: ["Telegram", "Telegram Helper"], route: .vpn),
                Rule(name: "Telegram servers", kind: .ip,
                     values: ["149.154.160.0/20", "91.108.0.0/16", "95.161.76.100/32", "194.221.250.50/32"], route: .vpn),
                Rule(name: "WhatsApp", kind: .website, values: ["whatsapp.com", "whatsapp.net"], route: .proxy),
            ]),
            RuleSet(name: "Work", rules: [
                Rule(name: "SSH and Git (port 22)", kind: .port, values: ["22"], route: .vpn),
                Rule(name: "AI apps and Terminal tools", kind: .app,
                     values: ["Claude", "Claude Helper", "Claude Helper (Renderer)", "claude", "ChatGPT", "codex",
                              "Codex (Aperitif)", "Antigravity", "Antigravity Helper", "language_server", "OpenCode",
                              "opencode", "curl", "wget", "python3", "python", "Python", "node", "osascript", "gh",
                              "zsh", "bash", "ping", "traceroute", "dig", "nslookup", "host", "ssh", "scp", "sftp",
                              "rsync", "perl", "ruby", "nc", "bun", "deno"], route: .proxy),
                Rule(name: "anthropic.com, openai.com", kind: .website,
                     values: ["geosite:anthropic", "geosite:openai", "geosite:google-gemini"], route: .proxy),
                Rule(name: "youtube.com", kind: .website, values: ["youtube.com", "googlevideo.com", "ytimg.com"],
                     route: .vpn, isEnabled: false),
            ]),
            RuleSet(name: "Russian sites", rules: [
                Rule(name: "Safari on Russian sites", kind: .app,
                     values: ["^/System/.*com\\.apple\\.WebKit\\.Networking"],
                     sites: ["geosite:category-ru", "geosite:yandex", "geoip:ru"], route: .direct),
                Rule(name: "Yandex Music on Russian sites", kind: .app,
                     values: ["YandexMusic", "Яндекс Музыка", "Яндекс Музыка Helper"],
                     sites: ["geosite:category-ru", "geosite:yandex", "geoip:ru"], route: .direct),
            ]),
            RuleSet(name: "Ads and trackers", isEnabled: false,
                    remote: RemotePreset(tags: ["geosite-category-ads-all"], sourceName: "sing-geosite", route: .block)),
        ]
    }

    /// The demo from the mockups: four proxies, two subscriptions.
    public static func make(secrets: SecretStore, now: Date = Date()) throws -> AppData {
        var d = AppData()
        d.setupCompleted = true
        d.mode = .mixed
        d.lastActiveMode = .mixed

        let main = ProxyConnection(name: "Main Proxy", host: "185.143.0.12", port: 1080, username: "alex",
                                   hasPassword: true, country: "France")
        let backup = ProxyConnection(name: "Backup Proxy", host: "91.204.13.7", port: 1080, username: "alex",
                                     hasPassword: true, country: "Germany")
        let work = ProxyConnection(name: "Work Proxy", host: "45.77.200.31", port: 1080, country: "Finland")
        let old = ProxyConnection(name: "Old Proxy", host: "198.51.100.77", port: 1080, isEnabled: false)
        d.proxies = [main, backup, work, old]
        try secrets.set(main.secretKey, "sandbox-password")
        try secrets.set(backup.secretKey, "sandbox-password")

        func subscription(_ name: String, body: String, url: String, selection: (([VPNServer]) -> ServerSelection)? = nil,
                          updated: TimeInterval) throws -> VPNSubscription {
            let links = try LinkParser.subscriptionLinks(from: body)
            let parsed = LinkParser.servers(fromLinks: links)
            var s = VPNSubscription(name: name, servers: parsed.servers, lastUpdated: now.addingTimeInterval(-updated))
            if let selection { s.selection = selection(parsed.servers) }
            try secrets.set(s.urlSecretKey, url)
            let outbounds = JSONValue.object(parsed.outbounds)
            try secrets.set(s.outboundsSecretKey, String(decoding: try outbounds.encoded(pretty: false), as: UTF8.self))
            return s
        }
        let lumen = try subscription("Lumen VPN", body: SandboxEngine.lumenSubscription,
                                     url: "https://lumen.example/sub/sandbox-token", updated: 12 * 60)
        let backupVPN = try subscription("Backup VPN", body: SandboxEngine.backupSubscription,
                                         url: "https://backup.example/sub/sandbox-token",
                                         selection: { servers in .server(servers.first { $0.name == "Poland 1" }?.id ?? "") },
                                         updated: 3 * 3600)
        d.subscriptions = [lumen, backupVPN]
        d.activeProxyID = main.id
        d.activeVPNID = lumen.id

        var sets = defaultRuleSets()
        // In the demo "Russian sites" is a GitHub preset, as in the mockups.
        sets[2] = RuleSet(name: "Russian sites",
                          remote: RemotePreset(tags: ["geosite-category-ru", "geoip-ru"], sourceName: "sing-geosite", route: .direct),
                          lastUpdated: now.addingTimeInterval(-5 * 3600))
        sets[3].lastUpdated = now.addingTimeInterval(-5 * 3600)
        d.routing = RoutingSettings(defaultRoute: .proxy, localNetworkDirect: true, blockQUIC: true, ruleSets: sets)
        d.settings.lastUpdateCheck = now.addingTimeInterval(-3 * 3600)
        return d
    }
}
