import Foundation

/// The XPC interface of the privileged helper (`BubbleZipHelper`), registered
/// with `SMAppService.daemon`. Every method answers with an error message or nil.
/// It mirrors the kit's root steps: install.sh, `sb on/off/reload`, uninstall.sh.
@objc public protocol BubbleZipHelperProtocol {
    func version(reply: @escaping (String) -> Void)
    func install(config: Data, singBoxPath: String, reply: @escaping (String?) -> Void)
    func start(config: Data, reply: @escaping (String?) -> Void)
    func stop(reply: @escaping (String?) -> Void)
    func apply(config: Data, reply: @escaping (String?) -> Void)
    func repairAnchor(reply: @escaping (String?) -> Void)
    func setDNS(servers: [String], reply: @escaping (String?) -> Void)
    func readLog(lines: Int, reply: @escaping (String?, String?) -> Void)
    func wallRuleCount(reply: @escaping (Int) -> Void)
    /// Empties the sing-box log (the file stays, owner and mode unchanged).
    func clearLog(reply: @escaping (String?) -> Void)
    func uninstall(reply: @escaping (String?) -> Void)
    /// Turns off HTTP/HTTPS/SOCKS/PAC proxies on every network service; the previous settings are saved.
    func disableSystemProxies(reply: @escaping (String?) -> Void)
    /// Stops and disables another sing-box launchd daemon (system domain).
    func stopForeignDaemon(label: String, reply: @escaping (String?) -> Void)
    /// Moves the kit's `sb` command aside (false) or back (true).
    func setKitCommand(enabled: Bool, reply: @escaping (String?) -> Void)
    /// Installs a downloaded .pkg after checking its signature and version (see `UpdateSignature`).
    func installUpdate(packagePath: String, version: String, signature: String, reply: @escaping (String?) -> Void)
}

/// Paths and names shared with the kit, so the app drives the same service and
/// the kit's `sb` keeps working next to it.
public enum KitPaths {
    public static let label = "com.local.singbox"
    public static let plist = "/Library/LaunchDaemons/com.local.singbox.plist"
    public static let anchorFile = "/etc/pf.anchors/com.local.singbox"
    public static let pfConf = "/etc/pf.conf"
    public static let libexec = "/usr/local/libexec/singbox"
    public static let support = "/Library/Application Support/singbox"
    public static let logFile = "/var/log/singbox.log"
    public static let group = "_singbox"
    public static let tunInterface = "utun99"
    /// Written by Bubble Zip's install, so a service set up by the kit's scripts can be told apart.
    public static let ownershipMarker = "/Library/Application Support/singbox/.bubblezip"
    public static let sbCommand = "/usr/local/bin/sb"
    public static let sbDisabled = "/usr/local/bin/sb.disabled-by-bubblezip"
    /// Xray carries the XHTTP servers. It runs as nobody, outside the group the wall
    /// lets out, so it reaches the internet only through sing-box.
    public static let xrayLabel = "com.local.singbox.xray"
    public static let xrayPlist = "/Library/LaunchDaemons/com.local.singbox.xray.plist"
    public static let xrayConfig = "/Library/Application Support/singbox/xray.json"
    public static let xrayLog = "/var/log/singbox-xray.log"
    /// Puts the wall up at boot on its own, without waiting for sing-box.
    public static let wallLabel = "com.local.singbox.wall"
    public static let wallPlist = "/Library/LaunchDaemons/com.local.singbox.wall.plist"
    /// Turns the protection off by hand when the app does not open.
    public static let rescueScript = "/usr/local/libexec/singbox/off.sh"
    /// sing-box's own default address for connection tests: an empty answer, code 204.
    public static let liveCheckURL = "https://www.gstatic.com/generate_204"
    public static var noInternetMessage: String { L("There is no internet through the proxy or VPN. The wall is up and your real address is hidden.") }
    /// The service log is emptied when it grows past this.
    public static let logLimit: UInt64 = 20_000_000
    public static let kitUpdaterLabel = "com.local.singbox.vless-refresh"

    public static let helperLabel = "com.bubblezip.app.helper"
    public static let helperPlistName = "com.bubblezip.app.helper.plist"
    public static let appBundleID = "com.bubblezip.app"

    // The helper as installed by the .pkg (builds without a Developer ID):
    // a root-owned copy outside the app, started by launchd on demand.
    public static let helperToolsDir = "/Library/PrivilegedHelperTools"
    /// One-shot job that runs the installer: the helper itself is replaced meanwhile.
    public static let updateLabel = "com.bubblezip.app.update"
    public static let updateDir = "/Library/PrivilegedHelperTools/com.bubblezip.app.update"
    public static let updateLog = "/var/log/bubblezip-update.log"
    public static let helperInstalledBinary = "/Library/PrivilegedHelperTools/com.bubblezip.app.helper"
    public static let helperDaemonPlist = "/Library/LaunchDaemons/com.bubblezip.app.helper.plist"
    /// Written by the installer: `app=<path>` and one `cdhash=<hex>` per architecture
    /// of the installed app. The helper accepts only that exact build.
    public static let helperClientPin = "/Library/PrivilegedHelperTools/com.bubblezip.app.helper.client"

    /// Reads the installer's pin file.
    public static func readClientPin(_ text: String) -> (app: String?, cdhashes: [String]) {
        var app: String?
        var hashes: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            if parts[0] == "app" { app = parts[1] }
            if parts[0] == "cdhash", parts[1].range(of: "^[0-9a-fA-F]{40,64}$", options: .regularExpression) != nil {
                hashes.append(parts[1].lowercased())
            }
        }
        return (app, hashes)
    }

    /// The kit's pf-killswitch.conf plus AirDrop: awdl0 and llw0 are Apple's
    /// device-to-device links and lead to no router. TCP to local addresses keeps state
    /// from any packet, so this Mac can answer a device that connected to it first.
    public static let killSwitchRules = """
    # sing-box global kill-switch anchor (com.local.singbox), installed by Bubble Zip.
    # Allowed: loopback, local network, DHCP, utun99 and sockets of group _singbox.
    pass quick on lo0 all no state
    pass out quick on utun99 all keep state
    pass quick on awdl0 all no state
    pass quick on llw0 all no state
    block drop out quick inet proto { tcp, udp } from any to { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10 } port { 53, 80, 443, 853, 5351, 1900 }
    block drop out quick inet6 proto { tcp, udp } from any to { fe80::/10, fc00::/7 } port { 53, 80, 443, 853, 5351, 1900 }
    pass out quick inet  proto tcp from any to { 127.0.0.0/8, 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10, 169.254.0.0/16 } flags any keep state
    pass out quick inet6 proto tcp from any to { ::1, fe80::/10, fc00::/7 } flags any keep state
    pass out quick inet  from any to { 127.0.0.0/8, 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10, 169.254.0.0/16, 224.0.0.0/4 } keep state
    pass out quick inet6 from any to { ::1, fe80::/10, fc00::/7, ff00::/8 } keep state
    pass out quick inet  proto udp from any port 68 to any port 67 keep state
    pass out quick proto { tcp, udp } all group _singbox keep state
    block drop out quick inet  all
    block drop out quick inet6 all

    """

    /// The first thing at boot: pf on, the anchor lines in pf.conf, the rules loaded and
    /// the connections opened before them dropped. A failed run is repeated by launchd
    /// every few seconds, so connections are dropped only by a run that succeeds, and
    /// only when the wall was not standing before it.
    /// A raw string: in a plain one `\"` loses its backslash and the shell its quotes.
    public static let wallScript = #"""
    #!/bin/bash
    # Entry point of com.local.singbox.wall (installed by Bubble Zip).
    set -u
    LABEL="com.local.singbox"
    RULES="/etc/pf.anchors/com.local.singbox"
    CONF="/etc/pf.conf"
    PFCTL="/sbin/pfctl"
    has_anchor() { "${PFCTL}" -sr 2>/dev/null | /usr/bin/grep -qF "anchor \"${LABEL}\""; }
    holds() {
        "${PFCTL}" -s info 2>/dev/null | /usr/bin/grep -qF "Status: Enabled" && has_anchor \
            && "${PFCTL}" -a "${LABEL}" -sr 2>/dev/null | /usr/bin/grep -qF "block drop out quick inet all"
    }
    [ -f "${RULES}" ] || exit 0
    STOOD=no
    holds && STOOD=yes
    if ! /usr/bin/grep -q "^anchor \"${LABEL}\"" "${CONF}" || ! /usr/bin/grep -q "^load anchor \"${LABEL}\"" "${CONF}"; then
        TMP="${CONF}.bubblezip"
        /usr/bin/grep -v "${LABEL}" "${CONF}" > "${TMP}" || true
        printf '\nanchor "%s"\nload anchor "%s" from "%s"\n' "${LABEL}" "${LABEL}" "${RULES}" >> "${TMP}"
        if "${PFCTL}" -nf "${TMP}" >/dev/null 2>&1; then
            /usr/sbin/chown root:wheel "${TMP}"
            /bin/chmod 644 "${TMP}"
            /bin/mv -f "${TMP}" "${CONF}"
        else
            /bin/rm -f "${TMP}"
        fi
    fi
    "${PFCTL}" -E >/dev/null 2>&1
    "${PFCTL}" -a "${LABEL}" -f "${RULES}" >/dev/null 2>&1 || exit 1
    has_anchor || "${PFCTL}" -f "${CONF}" >/dev/null 2>&1
    has_anchor || exit 1
    [ "${STOOD}" = yes ] || "${PFCTL}" -F states >/dev/null 2>&1
    exit 0

    """#

    public static let rescueScriptText = """
    #!/bin/bash
    # Turns Bubble Zip's protection off: sudo bash /usr/local/libexec/singbox/off.sh
    # Every app sees your real IP address after this, until you turn protection on again.
    for L in com.local.singbox.wall com.local.singbox com.local.singbox.xray; do
        /bin/launchctl disable "system/${L}" 2>/dev/null
        /bin/launchctl bootout "system/${L}" 2>/dev/null
    done
    /sbin/pfctl -a com.local.singbox -F all 2>/dev/null
    echo "Bubble Zip protection is off."

    """

    public static func wallDaemonPlist() -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key><string>\(wallLabel)</string>
            <key>UserName</key><string>root</string>
            <key>GroupName</key><string>wheel</string>
            <key>ProgramArguments</key>
            <array>
                <string>/bin/bash</string>
                <string>\(libexec)/wall.sh</string>
            </array>
            <key>RunAtLoad</key><true/>
            <key>KeepAlive</key>
            <dict><key>SuccessfulExit</key><false/></dict>
            <key>ThrottleInterval</key><integer>5</integer>
        </dict>
        </plist>

        """
    }

    /// The kit's run-daemon.sh plus a limit on the log size.
    public static let runDaemonScript = """
    #!/bin/bash
    # Entry point of com.local.singbox (installed by Bubble Zip): wall up, then sing-box.
    set -euo pipefail
    CONFIG_FILE="${1:?config.json path required}"
    WORK_DIR="${2:?work dir required}"
    SINGBOX_BIN="/usr/local/libexec/singbox/sing-box"
    ANCHOR_FILE="/etc/pf.anchors/com.local.singbox"
    /sbin/pfctl -E >/dev/null 2>&1 || true
    if [ -f "${ANCHOR_FILE}" ]; then
        /sbin/pfctl -a com.local.singbox -f "${ANCHOR_FILE}"
    fi
    LOG_FILE="/var/log/singbox.log"
    if [ "$(/usr/bin/stat -f %z "${LOG_FILE}" 2>/dev/null || echo 0)" -gt \(logLimit) ]; then : > "${LOG_FILE}"; fi
    exec "${SINGBOX_BIN}" run -c "${CONFIG_FILE}" -D "${WORK_DIR}"

    """

    /// Starts Xray as nobody. The config holds server keys and stays readable by root
    /// only: it goes in through standard input. "test" only checks the config.
    public static let runXrayScript = """
    #!/bin/bash
    # Entry point of com.local.singbox.xray (installed by Bubble Zip).
    set -euo pipefail
    CONFIG_FILE="${1:?xray.json path required}"
    XRAY_BIN="/usr/local/libexec/singbox/xray"
    CHECK=()
    if [ "${2:-}" = "test" ]; then CHECK=(-test); fi
    cd /
    exec /usr/bin/sudo -n -u nobody -g nobody -- "${XRAY_BIN}" run ${CHECK[@]+"${CHECK[@]}"} -config stdin: < "${CONFIG_FILE}"

    """

    public static func xrayDaemonPlist() -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key><string>\(xrayLabel)</string>
            <key>UserName</key><string>root</string>
            <key>GroupName</key><string>wheel</string>
            <key>ProgramArguments</key>
            <array>
                <string>/bin/bash</string>
                <string>\(libexec)/run-xray.sh</string>
                <string>\(xrayConfig)</string>
            </array>
            <key>RunAtLoad</key><true/>
            <key>KeepAlive</key><true/>
            <key>ThrottleInterval</key><integer>10</integer>
            <key>StandardOutPath</key><string>\(xrayLog)</string>
            <key>StandardErrorPath</key><string>\(xrayLog)</string>
        </dict>
        </plist>

        """
    }

    /// Xray ships inside the app and is taken only from there.
    public static func bundledXray(resources: URL?) -> String? {
        guard let p = resources?.appendingPathComponent("xray").path,
              FileManager.default.isExecutableFile(atPath: p) else { return nil }
        return p
    }

    public static func daemonPlist() -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key><string>\(label)</string>
            <key>UserName</key><string>root</string>
            <key>GroupName</key><string>\(group)</string>
            <key>ProgramArguments</key>
            <array>
                <string>/bin/bash</string>
                <string>\(libexec)/run-daemon.sh</string>
                <string>\(support)/config.json</string>
                <string>\(support)</string>
            </array>
            <key>WorkingDirectory</key><string>\(support)</string>
            <key>RunAtLoad</key><true/>
            <key>KeepAlive</key><true/>
            <key>ThrottleInterval</key><integer>10</integer>
            <key>StandardOutPath</key><string>\(logFile)</string>
            <key>StandardErrorPath</key><string>\(logFile)</string>
        </dict>
        </plist>

        """
    }

    /// sing-box candidates: inside the app first, then Homebrew.
    public static func singBoxCandidates(bundleResources: URL?) -> [String] {
        var c: [String] = []
        if let r = bundleResources { c.append(r.appendingPathComponent("sing-box").path) }
        c += ["/opt/homebrew/bin/sing-box", "/usr/local/bin/sing-box"]
        return c
    }
}
