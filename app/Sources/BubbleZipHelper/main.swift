import Foundation
import Security
import BubbleZipCore

// Privileged helper, registered by the app with SMAppService.daemon. It runs
// as root and does only the kit's root steps. Only the Bubble Zip app with
// the same signing team may connect.

enum HelperError: Error, CustomStringConvertible {
    case step(String)
    var description: String { if case .step(let s) = self { return s }; return "error" }
}

struct Root {
    static let fm = FileManager.default
    /// Every call comes on its own XPC connection, so without this “off” could run in the
    /// middle of a start and leave the service on without the wall.
    static let turn = HelperTurn()

    @discardableResult
    static func run(_ path: String, _ args: [String], allowFail: Bool = false) throws -> String {
        let r = Shell.run(path, args)
        if r.status != 0 && !allowFail {
            throw HelperError.step("\((path as NSString).lastPathComponent) \(args.joined(separator: " ")) failed: \(r.reason.prefix(300))")
        }
        return r.output
    }

    static func write(_ data: Data, to path: String, mode: Int, owner: String = "root", group: String = "wheel") throws {
        let tmp = path + ".tmp-\(UUID().uuidString.prefix(8))"
        guard fm.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: mode]) else {
            throw HelperError.step("cannot write \(path)")
        }
        try run("/usr/sbin/chown", ["\(owner):\(group)", tmp])
        try replace(path, with: tmp)
    }

    /// In one step: at any moment, a power cut included, either the old or the new file is there.
    static func replace(_ path: String, with new: String) throws {
        guard rename(new, path) == 0 else {
            let why = String(cString: strerror(errno))
            try? fm.removeItem(atPath: new)
            throw HelperError.step("cannot write \(path) (\(why))")
        }
    }

    static func mkdir(_ path: String, mode: Int) throws {
        try fm.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: nil)
        try run("/usr/sbin/chown", ["root:wheel", path])
        try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
    }

    static var serviceLoaded: Bool {
        Shell.run("/bin/launchctl", ["print", "system/\(KitPaths.label)"]).status == 0
    }

    static func waitTun(_ tries: Int = 30) -> Bool {
        for _ in 0..<tries where !turn.offIsWaiting {
            if Shell.run("/sbin/ifconfig", [KitPaths.tunInterface]).status == 0 { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }

    // MARK: config

    /// Copies the .srs files a config refers to into the root-owned folder and
    /// rewrites their paths, so root never reads files from the user's home.
    static func prepareConfig(_ data: Data) throws -> Data {
        var cfg = try JSONValue.parse(data)
        guard case .object(var route)? = cfg["route"] else { return data }
        let rulesDir = KitPaths.support + "/rules"
        try mkdir(rulesDir, mode: 0o755)
        var defs: [JSONValue] = []
        for def in route["rule_set"]?.arrayValue ?? [] {
            guard case .object(var d) = def, let src = d["path"]?.stringValue else { defs.append(def); continue }
            let name = (src as NSString).lastPathComponent
            guard name.range(of: #"^[a-z0-9][a-z0-9-]*\.srs$"#, options: .regularExpression) != nil,
                  let bytes = fm.contents(atPath: src) else {
                throw HelperError.step("rule database \(name) is missing or has a bad name")
            }
            let dst = rulesDir + "/" + name
            try write(bytes, to: dst, mode: 0o644)
            d["path"] = .string(dst)
            defs.append(.object(d))
        }
        route["rule_set"] = .array(defs)
        cfg["route"] = .object(route)
        return try cfg.encoded()
    }

    /// Returns false when the running sing-box can keep running: only the chosen VPN
    /// server differs, and the app switches that live.
    @discardableResult
    static func installConfig(_ data: Data) throws -> Bool {
        let service = try ServiceConfig(decoding: data)
        // Xray first: if it refuses its half, nothing has changed yet.
        let xrayCandidate = KitPaths.support + "/xray.candidate.json"
        defer { try? fm.removeItem(atPath: xrayCandidate) }
        try mkdir(KitPaths.support, mode: 0o755)
        if let xray = service.xray {
            try refreshXrayFiles()
            try write(try xray.encoded(), to: xrayCandidate, mode: 0o600)
            let check = Shell.run("/bin/bash", [KitPaths.libexec + "/run-xray.sh", xrayCandidate, "test"])
            guard check.status == 0 else {
                throw HelperError.step("Xray rejected the XHTTP servers: \(check.reason.suffix(300))")
            }
        }
        let prepared = try prepareConfig(try service.singBox.encoded())
        try mkdir(KitPaths.support, mode: 0o755)
        let candidate = KitPaths.support + "/config.candidate.json"
        try write(prepared, to: candidate, mode: 0o600)
        let bin = KitPaths.libexec + "/sing-box"
        if fm.isExecutableFile(atPath: bin) {
            let check = Shell.run(bin, ["check", "-c", candidate])
            guard check.status == 0 else {
                try? fm.removeItem(atPath: candidate)
                throw HelperError.step("sing-box rejected the config: \(check.reason.prefix(400))")
            }
        }
        let dst = KitPaths.support + "/config.json"
        let old = fm.contents(atPath: dst).flatMap { try? JSONValue.parse($0) }
        let oldXray = fm.contents(atPath: KitPaths.xrayConfig).flatMap { try? JSONValue.parse($0) }
        let new = try JSONValue.parse(prepared)
        try replace(dst, with: candidate)
        if service.xray != nil {
            try replace(KitPaths.xrayConfig, with: xrayCandidate)
        } else if fm.fileExists(atPath: KitPaths.xrayConfig) {
            try fm.removeItem(atPath: KitPaths.xrayConfig)
        }
        guard let old, oldXray == service.xray else { return true }
        return !KitExporter.differsOnlyInServer(old, new)
    }

    // MARK: Xray (XHTTP servers)

    static func refreshXrayFiles() throws {
        guard let src = Helper.resourceDirectories().lazy.compactMap({ KitPaths.bundledXray(resources: $0) }).first
        else { throw HelperError.step("Xray is missing from the app") }
        try mkdir(KitPaths.libexec, mode: 0o755)
        try refreshBinary(from: src, to: KitPaths.libexec + "/xray")
        try writeIfDifferent(Data(KitPaths.runXrayScript.utf8), to: KitPaths.libexec + "/run-xray.sh", mode: 0o755)
    }

    /// Copies a program from the app when it changed. The service runs it as root, so a
    /// file that an ordinary process could have replaced is refused.
    static func refreshBinary(from src: String, to dst: String) throws {
        guard let h = FileHandle(forReadingAtPath: src) else { throw HelperError.step("Cannot read \(src)") }
        defer { try? h.close() }
        var st = stat()
        guard fstat(h.fileDescriptor, &st) == 0 else { throw HelperError.step("Cannot read \(src)") }
        if Helper.installedByPackage, st.st_uid != 0 || st.st_mode & 0o022 != 0 {
            throw HelperError.step("\(src) was changed after the installation. Install Bubble Zip again.")
        }
        let stamp = Data("\(st.st_ino) \(st.st_size) \(st.st_mtimespec.tv_sec) \(st.st_ctimespec.tv_sec)".utf8)
        if fm.fileExists(atPath: dst), fm.contents(atPath: dst + ".stamp") == stamp { return }
        try writeIfDifferent(try h.readToEnd() ?? Data(), to: dst, mode: 0o755)
        try write(stamp, to: dst + ".stamp", mode: 0o644)
    }

    @discardableResult
    static func writeIfDifferent(_ data: Data, to path: String, mode: Int) throws -> Bool {
        guard fm.contents(atPath: path) != data else { return false }
        try write(data, to: path, mode: mode)
        return true
    }

    static func xrayStop() {
        _ = Shell.run("/bin/launchctl", ["bootout", "system/\(KitPaths.xrayLabel)"])
    }

    /// Runs Xray only while the config needs it. sing-box does not depend on it:
    /// without Xray the XHTTP servers fail and nothing goes around the tunnel.
    static func xraySync() throws {
        guard fm.fileExists(atPath: KitPaths.xrayConfig) else {
            xrayStop()
            try? fm.removeItem(atPath: KitPaths.xrayPlist)
            return
        }
        if !fm.fileExists(atPath: KitPaths.xrayLog) { fm.createFile(atPath: KitPaths.xrayLog, contents: nil) }
        try run("/usr/sbin/chown", ["root:wheel", KitPaths.xrayLog])
        try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: KitPaths.xrayLog)
        let plistChanged = try writeIfDifferent(Data(KitPaths.xrayDaemonPlist().utf8), to: KitPaths.xrayPlist, mode: 0o644)
        let target = "system/\(KitPaths.xrayLabel)"
        if !plistChanged, Shell.run("/bin/launchctl", ["print", target]).status == 0 {
            try run("/bin/launchctl", ["kickstart", "-k", target])
            return
        }
        xrayStop()
        _ = Shell.run("/bin/launchctl", ["enable", target])
        if Shell.run("/bin/launchctl", ["bootstrap", "system", KitPaths.xrayPlist]).status != 0 {
            Thread.sleep(forTimeInterval: 3)
            try run("/bin/launchctl", ["bootstrap", "system", KitPaths.xrayPlist])
        }
    }

    // MARK: refresh after an app update

    /// Brings an installed service up to this version of the app: the wall, the start
    /// script and sing-box. Only for a service Bubble Zip installed itself.
    static func refreshService() throws {
        guard fm.fileExists(atPath: KitPaths.ownershipMarker) else { return }
        try installWallFiles()
        let rules = Data(KitPaths.killSwitchRules.utf8)
        if fm.contents(atPath: KitPaths.anchorFile) != rules {
            let tmp = KitPaths.support + "/anchor.candidate"
            defer { try? fm.removeItem(atPath: tmp) }
            try write(rules, to: tmp, mode: 0o644)
            guard Shell.run("/sbin/pfctl", ["-nf", tmp]).status == 0 else { throw HelperError.step("pf rules are invalid") }
            try write(rules, to: KitPaths.anchorFile, mode: 0o644)
            // pfctl swaps the whole anchor at once: there is no moment without the wall.
            if serviceLoaded { try wallUp() }
        }
        try writeIfDifferent(Data(KitPaths.runDaemonScript.utf8), to: KitPaths.libexec + "/run-daemon.sh", mode: 0o755)
        if let src = Helper.resourceDirectories().map({ $0.appendingPathComponent("sing-box").path })
            .first(where: { fm.isExecutableFile(atPath: $0) }) {
            try refreshBinary(from: src, to: KitPaths.libexec + "/sing-box")
        }
    }

    // MARK: update

    /// The package is copied into a root-only folder first and checked there, so it cannot
    /// be swapped between the check and the installation.
    static func installUpdate(from path: String, version: String, signature: String) throws {
        guard Helper.installedByPackage else { throw HelperError.step("This build updates through the installer.") }
        guard let pin = try? String(contentsOfFile: KitPaths.helperClientPin, encoding: .utf8),
              let app = KitPaths.readClientPin(pin).app,
              let info = NSDictionary(contentsOfFile: app + "/Contents/Info.plist"),
              let installed = info["CFBundleShortVersionString"] as? String else {
            throw HelperError.step("The installed version is unknown.")
        }
        guard Shell.run("/bin/launchctl", ["print", "system/\(KitPaths.updateLabel)"]).output.contains("state = running") == false else {
            throw HelperError.step("An update is already being installed.")
        }
        let dir = KitPaths.updateDir
        try? fm.removeItem(atPath: dir)
        try mkdir(dir, mode: 0o700)
        do {
            let pkg = dir + "/update.pkg"
            try copyRegularFile(from: path, to: pkg, limit: 1 << 30)
            try UpdateSignature.verify(package: pkg, version: version, signature: signature, installed: installed)
            try write(Data(updateScript.utf8), to: dir + "/run.sh", mode: 0o700)
            let job: [String: Any] = ["Label": KitPaths.updateLabel, "RunAtLoad": true,
                                      "ProgramArguments": ["/bin/bash", dir + "/run.sh", app],
                                      "StandardOutPath": KitPaths.updateLog, "StandardErrorPath": KitPaths.updateLog]
            let plist = dir + "/job.plist"
            try write(try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0), to: plist, mode: 0o644)
            _ = Shell.run("/bin/launchctl", ["bootout", "system/\(KitPaths.updateLabel)"])
            try run("/bin/launchctl", ["bootstrap", "system", plist])
        } catch {
            try? fm.removeItem(atPath: dir)
            throw error
        }
    }

    static func copyRegularFile(from src: String, to dst: String, limit: Int64) throws {
        let fd = open(src, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw HelperError.step("The downloaded update cannot be read.") }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size > 0, st.st_size <= limit,
              fm.createFile(atPath: dst, contents: nil, attributes: [.posixPermissions: 0o600]),
              let output = FileHandle(forWritingAtPath: dst) else {
            throw HelperError.step("The downloaded update cannot be read.")
        }
        defer { try? output.close() }
        var copied: Int64 = 0
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            copied += Int64(chunk.count)
            guard copied <= limit else { throw HelperError.step("The downloaded update is too large.") }
            try output.write(contentsOf: chunk)
        }
    }

    /// The package's own scripts quit the app, replace the helper and open the app again.
    /// When the installer fails, the helper and the app that are still there are started.
    static let updateScript = """
    #!/bin/bash
    APP="$1"
    DIR="\(KitPaths.updateDir)"
    PLIST="\(KitPaths.helperDaemonPlist)"
    sleep 1
    echo "$(/bin/date '+%Y-%m-%d %H:%M:%S') installing"
    if /usr/sbin/installer -pkg "$DIR/update.pkg" -target /; then
        echo "installed"
    else
        echo "the installer failed"
        /bin/launchctl print "system/\(KitPaths.helperLabel)" >/dev/null 2>&1 || /bin/launchctl bootstrap system "$PLIST"
        U="$(/usr/bin/stat -f %Su /dev/console)"
        if [ -n "$U" ] && [ "$U" != root ] && [ "$U" != loginwindow ]; then
            /bin/launchctl asuser "$(/usr/bin/id -u "$U")" /usr/bin/sudo -H -u "$U" /usr/bin/open "$APP"
        fi
    fi
    /bin/rm -rf "$DIR"
    /bin/launchctl bootout "system/\(KitPaths.updateLabel)"
    """

    // MARK: pf

    /// True when pf.conf had to be repaired.
    @discardableResult
    static func ensureAnchorLines() throws -> Bool {
        let conf = (try? String(contentsOfFile: KitPaths.pfConf, encoding: .utf8)) ?? ""
        let anchor = "anchor \"\(KitPaths.label)\""
        let load = "load anchor \"\(KitPaths.label)\" from \"\(KitPaths.anchorFile)\""
        let lines = conf.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let hasAnchor = lines.contains { $0.hasPrefix(anchor) }
        let hasLoad = lines.contains { $0.hasPrefix("load anchor \"\(KitPaths.label)\"") }
        guard !(hasAnchor && hasLoad) else { return false }
        let backups = KitPaths.support + "/backups"
        try mkdir(backups, mode: 0o700)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        try? fm.copyItem(atPath: KitPaths.pfConf, toPath: "\(backups)/pf.conf.\(stamp)")
        var out = conf
        if !out.hasSuffix("\n") { out += "\n" }
        if !hasAnchor { out += "\n# sing-box global kill-switch\n\(anchor)\n" }
        if !hasLoad { out += "\(load)\n" }
        let tmp = KitPaths.pfConf + ".bubblezip"
        try write(Data(out.utf8), to: tmp, mode: 0o644)
        guard Shell.run("/sbin/pfctl", ["-nf", tmp]).status == 0 else {
            try? fm.removeItem(atPath: tmp)
            throw HelperError.step("pf did not accept the updated pf.conf; nothing changed")
        }
        try replace(KitPaths.pfConf, with: tmp)
        try run("/sbin/pfctl", ["-f", KitPaths.pfConf], allowFail: true)
        return true
    }

    /// Connections opened before the wall would live on in pf's state table, so they
    /// are dropped when the wall was not standing yet.
    static func wallUp() throws {
        let stood = wallHolds()
        try run("/sbin/pfctl", ["-E"], allowFail: true)
        try run("/sbin/pfctl", ["-a", KitPaths.label, "-f", KitPaths.anchorFile])
        if !mainRulesHaveAnchor { try run("/sbin/pfctl", ["-f", KitPaths.pfConf], allowFail: true) }
        if !stood { _ = Shell.run("/sbin/pfctl", ["-F", "states"]) }
    }

    static func wallDown() { _ = Shell.run("/sbin/pfctl", ["-a", KitPaths.label, "-F", "all"]) }

    static var mainRulesHaveAnchor: Bool {
        Shell.run("/sbin/pfctl", ["-sr"]).output.contains("anchor \"\(KitPaths.label)\"")
    }

    /// Read from pf itself. Nothing is sent to the network to find out.
    static func wallHolds() -> Bool {
        Shell.run("/sbin/pfctl", ["-s", "info"]).output.contains("Status: Enabled")
            && mainRulesHaveAnchor
            && Shell.run("/sbin/pfctl", ["-a", KitPaths.label, "-sr"]).output.contains("block drop out quick inet all")
    }

    static func installWallFiles() throws {
        try writeIfDifferent(Data(KitPaths.wallScript.utf8), to: KitPaths.libexec + "/wall.sh", mode: 0o755)
        try writeIfDifferent(Data(KitPaths.rescueScriptText.utf8), to: KitPaths.rescueScript, mode: 0o755)
        try writeIfDifferent(Data(KitPaths.wallDaemonPlist().utf8), to: KitPaths.wallPlist, mode: 0o644)
    }

    /// Registers the boot job. Its first run repeats what `wallUp` has just done, so it
    /// is loaded before sing-box starts.
    static func wallServiceOn() throws {
        guard fm.fileExists(atPath: KitPaths.wallPlist) else { return }
        let target = "system/\(KitPaths.wallLabel)"
        _ = Shell.run("/bin/launchctl", ["enable", target])
        guard Shell.run("/bin/launchctl", ["print", target]).status != 0 else { return }
        try run("/bin/launchctl", ["bootstrap", "system", KitPaths.wallPlist])
        Thread.sleep(forTimeInterval: 1)
    }

    /// The person turned protection off on purpose: it stays off after a restart too.
    static func protectionOff() {
        for label in [KitPaths.wallLabel, KitPaths.label, KitPaths.xrayLabel] {
            _ = Shell.run("/bin/launchctl", ["disable", "system/\(label)"])
        }
        _ = Shell.run("/bin/launchctl", ["bootout", "system/\(KitPaths.wallLabel)"])
        serviceStop()
        xrayStop()
        wallDown()
    }

    static func serviceStart() throws {
        if serviceLoaded {
            try run("/bin/launchctl", ["kickstart", "-k", "system/\(KitPaths.label)"])
        } else {
            _ = Shell.run("/bin/launchctl", ["enable", "system/\(KitPaths.label)"])
            if Shell.run("/bin/launchctl", ["bootstrap", "system", KitPaths.plist]).status != 0 {
                Thread.sleep(forTimeInterval: 3)
                try run("/bin/launchctl", ["bootstrap", "system", KitPaths.plist])
            }
        }
    }

    static func serviceStop() {
        _ = Shell.run("/bin/launchctl", ["bootout", "system/\(KitPaths.label)"])
        Thread.sleep(forTimeInterval: 1)
    }

    /// Asks through the app's own local port, whose only way out is the proxy or the
    /// VPN. A plain request could leave with the real address.
    static func liveCheck() -> Bool {
        // The proxy probe first; a VPN-only setup has just the second one.
        for _ in 0..<3 {
            for port in [KitExporter.probeProxyPort, KitExporter.probeVPNPort] where !turn.offIsWaiting {
                let code = Shell.run("/usr/bin/curl", ["-s", "-o", "/dev/null", "-w", "%{http_code}", "--noproxy", "",
                                                       "-x", "socks5h://127.0.0.1:\(port)",
                                                       "--max-time", "10", KitPaths.liveCheckURL]).output
                if code == "204" { return true }
            }
            if turn.offIsWaiting { break }
            Thread.sleep(forTimeInterval: 2)
        }
        return false
    }

    // MARK: Settings Bubble Zip changes (saved once, restored on uninstall)

    static var backupsDir: String { KitPaths.support + "/backups" }

    static func networkServices() -> [String] {
        Shell.run("/usr/sbin/networksetup", ["-listallnetworkservices"]).output
            .split(separator: "\n").dropFirst().map(String.init).filter { !$0.hasPrefix("*") && !$0.isEmpty }
    }

    static func saveOnce(_ name: String, _ value: JSONValue) throws {
        let path = backupsDir + "/" + name
        guard !fm.fileExists(atPath: path) else { return }
        try mkdir(backupsDir, mode: 0o700)
        try write(try value.encoded(), to: path, mode: 0o600)
    }

    static func loadBackup(_ name: String) -> JSONValue? {
        fm.contents(atPath: backupsDir + "/" + name).flatMap { try? JSONValue.parse($0) }
    }

    /// DNS per network service before Bubble Zip changed it ("empty" = from DHCP).
    static func backupDNS() throws {
        var o: [String: JSONValue] = [:]
        for svc in networkServices() {
            let out = Shell.run("/usr/sbin/networksetup", ["-getdnsservers", svc]).output
            let servers = out.split(separator: "\n").map(String.init).filter { KitConfigBuilderAccess.isIP($0) }
            o[svc] = .array((servers.isEmpty ? ["empty"] : servers).map(JSONValue.string))
        }
        try saveOnce("dns.json", .object(o))
    }

    static func restoreDNS() {
        guard let o = loadBackup("dns.json")?.objectValue else { return }
        for (svc, servers) in o { _ = Shell.run("/usr/sbin/networksetup", ["-setdnsservers", svc] + servers.stringArray) }
        try? fm.removeItem(atPath: backupsDir + "/dns.json")
    }

    static let proxyKinds: [(get: String, set: String, state: String)] = [
        ("-getwebproxy", "-setwebproxy", "-setwebproxystate"),
        ("-getsecurewebproxy", "-setsecurewebproxy", "-setsecurewebproxystate"),
        ("-getsocksfirewallproxy", "-setsocksfirewallproxy", "-setsocksfirewallproxystate"),
    ]

    static func field(_ out: String, _ key: String) -> String? {
        out.split(separator: "\n").first { $0.hasPrefix(key + ":") }
            .map { $0.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces) }
    }

    /// Turns every system proxy off, saving what was on.
    static func disableSystemProxies() throws {
        var saved: [String: JSONValue] = [:]
        for svc in networkServices() {
            var entry: [String: JSONValue] = [:]
            for k in proxyKinds {
                let out = Shell.run("/usr/sbin/networksetup", [k.get, svc]).output
                if field(out, "Enabled") == "Yes", let host = field(out, "Server"), let port = field(out, "Port") {
                    entry[k.set] = ["host": .string(host), "port": .string(port)]
                }
                _ = Shell.run("/usr/sbin/networksetup", [k.state, svc, "off"])
            }
            let pac = Shell.run("/usr/sbin/networksetup", ["-getautoproxyurl", svc]).output
            if field(pac, "Enabled") == "Yes", let url = field(pac, "URL") { entry["pac"] = .string(url) }
            _ = Shell.run("/usr/sbin/networksetup", ["-setautoproxystate", svc, "off"])
            if !entry.isEmpty { saved[svc] = .object(entry) }
        }
        try saveOnce("proxies.json", .object(saved))
    }

    static func restoreSystemProxies() {
        guard let o = loadBackup("proxies.json")?.objectValue else { return }
        for (svc, entry) in o {
            for k in proxyKinds {
                guard let e = entry[k.set], let host = e["host"]?.stringValue, let port = e["port"]?.stringValue else { continue }
                _ = Shell.run("/usr/sbin/networksetup", [k.set, svc, host, port])
                _ = Shell.run("/usr/sbin/networksetup", [k.state, svc, "on"])
            }
            if let url = entry["pac"]?.stringValue {
                _ = Shell.run("/usr/sbin/networksetup", ["-setautoproxyurl", svc, url])
                _ = Shell.run("/usr/sbin/networksetup", ["-setautoproxystate", svc, "on"])
            }
        }
        try? fm.removeItem(atPath: backupsDir + "/proxies.json")
    }

    /// The kit's `sb` would rebuild the config from its own files; moved aside while Bubble Zip runs it.
    static func setKitCommand(enabled: Bool) throws {
        if enabled {
            guard fm.fileExists(atPath: KitPaths.sbDisabled) || (try? fm.destinationOfSymbolicLink(atPath: KitPaths.sbDisabled)) != nil else { return }
            if (try? fm.destinationOfSymbolicLink(atPath: KitPaths.sbCommand)) == nil, !fm.fileExists(atPath: KitPaths.sbCommand) {
                try fm.moveItem(atPath: KitPaths.sbDisabled, toPath: KitPaths.sbCommand)
            }
        } else {
            guard let target = try? fm.destinationOfSymbolicLink(atPath: KitPaths.sbCommand), target.hasSuffix("/scripts/sb") else {
                throw HelperError.step("/usr/local/bin/sb is not the kit's command; left as is")
            }
            try? fm.removeItem(atPath: KitPaths.sbDisabled)
            try fm.moveItem(atPath: KitPaths.sbCommand, toPath: KitPaths.sbDisabled)
        }
    }

    /// Stops another sing-box daemon. Only labels whose plist runs sing-box.
    static func stopForeignDaemon(_ label: String) throws {
        guard label.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil,
              label != KitPaths.label, label != KitPaths.helperLabel else { throw HelperError.step("Not allowed: \(label)") }
        let plist = "/Library/LaunchDaemons/\(label).plist"
        guard let text = try? String(contentsOfFile: plist, encoding: .utf8), text.contains("sing-box") else {
            throw HelperError.step("\(label) is not a sing-box service")
        }
        _ = Shell.run("/bin/launchctl", ["bootout", "system/\(label)"])
        _ = Shell.run("/bin/launchctl", ["disable", "system/\(label)"])
    }

    // MARK: install (install.sh)

    static func install(config: Data, singBoxPath: String) throws {
        let allowed = Helper.allowedSingBoxPaths()
        let real = (singBoxPath as NSString).resolvingSymlinksInPath
        guard allowed.contains(where: { ($0 as NSString).resolvingSymlinksInPath == real }),
              fm.isExecutableFile(atPath: real) else {
            throw HelperError.step("sing-box path is not allowed: \(singBoxPath)")
        }
        let firstInstall = !fm.fileExists(atPath: KitPaths.plist)
        var changed = false, protected = false
        do {
            // 1. Root copies
            try mkdir(KitPaths.libexec, mode: 0o755)
            try mkdir(KitPaths.support, mode: 0o755)
            guard let bin = fm.contents(atPath: real) else { throw HelperError.step("cannot read sing-box") }
            try write(bin, to: KitPaths.libexec + "/sing-box", mode: 0o755)
            try write(Data(KitPaths.runDaemonScript.utf8), to: KitPaths.libexec + "/run-daemon.sh", mode: 0o755)
            try installConfig(config)
            fm.createFile(atPath: KitPaths.ownershipMarker, contents: Data("installed by Bubble Zip\n".utf8),
                          attributes: [.posixPermissions: 0o644])
            if !fm.fileExists(atPath: KitPaths.logFile) { fm.createFile(atPath: KitPaths.logFile, contents: nil) }
            try run("/usr/sbin/chown", ["root:wheel", KitPaths.logFile])
            try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: KitPaths.logFile)

            // 2. Group _singbox: the wall lets only its sockets out.
            if Shell.run("/usr/bin/dscl", [".", "-read", "/Groups/\(KitPaths.group)"]).status != 0 {
                let used = Set(Shell.run("/usr/bin/dscl", [".", "-list", "/Groups", "PrimaryGroupID"]).output
                    .split(separator: "\n").compactMap { $0.split(separator: " ").last.flatMap { Int($0) } })
                var gid = 450
                while used.contains(gid) { gid += 1 }
                try run("/usr/bin/dscl", [".", "-create", "/Groups/\(KitPaths.group)"])
                try run("/usr/bin/dscl", [".", "-create", "/Groups/\(KitPaths.group)", "PrimaryGroupID", "\(gid)"])
                try run("/usr/bin/dscl", [".", "-create", "/Groups/\(KitPaths.group)", "RealName", "sing-box firewall group"])
                try run("/usr/bin/dscl", [".", "-create", "/Groups/\(KitPaths.group)", "Password", "*"])
            }

            // 3. Service
            changed = true
            try write(Data(KitPaths.daemonPlist().utf8), to: KitPaths.plist, mode: 0o644)

            // 4. Wall
            let anchorTmp = KitPaths.support + "/anchor.candidate"
            try write(Data(KitPaths.killSwitchRules.utf8), to: anchorTmp, mode: 0o644)
            guard Shell.run("/sbin/pfctl", ["-nf", anchorTmp]).status == 0 else { throw HelperError.step("pf rules are invalid") }
            try? fm.removeItem(atPath: anchorTmp)
            try write(Data(KitPaths.killSwitchRules.utf8), to: KitPaths.anchorFile, mode: 0o644)
            try installWallFiles()
            try ensureAnchorLines()
            try wallUp()
            guard wallHolds() else { throw HelperError.step("The wall did not load. Nothing is protected yet.") }
            protected = true
            try wallServiceOn()

            // 5. Start and check.
            serviceStop()
            try xraySync()
            try serviceStart()
            guard waitTun() else { throw HelperError.step("utun99 did not come up") }
            guard wallHolds() else { throw HelperError.step("The wall did not stay up") }
            guard liveCheck() else { throw HelperError.step(KitPaths.noInternetMessage) }
        } catch {
            // Once the wall stands it stays, even if the proxy does not answer: opening
            // the internet would show the real address. The person decides in the app.
            if changed, firstInstall, !protected {
                _ = Shell.run("/bin/launchctl", ["bootout", "system/\(KitPaths.wallLabel)"])
                try? fm.removeItem(atPath: KitPaths.wallPlist)
                serviceStop()
                xrayStop()
                try? fm.removeItem(atPath: KitPaths.xrayPlist)
                try? fm.removeItem(atPath: KitPaths.plist)
                wallDown()
                try? fm.removeItem(atPath: KitPaths.anchorFile)
            }
            throw error
        }
    }

    // MARK: uninstall (uninstall.sh)

    static func uninstall() throws {
        // Put back what Bubble Zip changed (the backups live in the folder removed below).
        restoreDNS()
        restoreSystemProxies()
        try? setKitCommand(enabled: true)
        protectionOff()
        try? fm.removeItem(atPath: KitPaths.wallPlist)
        try? fm.removeItem(atPath: KitPaths.xrayPlist)
        try? fm.removeItem(atPath: KitPaths.xrayLog)
        try? fm.removeItem(atPath: KitPaths.plist)
        // Leave no "disabled" marks behind for a later install.
        for label in [KitPaths.wallLabel, KitPaths.label, KitPaths.xrayLabel] {
            _ = Shell.run("/bin/launchctl", ["enable", "system/\(label)"])
        }
        if let conf = try? String(contentsOfFile: KitPaths.pfConf, encoding: .utf8), conf.contains(KitPaths.label) {
            try? fm.copyItem(atPath: KitPaths.pfConf, toPath: "/etc/pf.conf.before-singbox-uninstall")
            let cleaned = conf.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.contains(KitPaths.label) && $0 != "# sing-box global kill-switch" }
                .joined(separator: "\n")
            let tmp = KitPaths.pfConf + ".bubblezip"
            try write(Data(cleaned.utf8), to: tmp, mode: 0o644)
            if Shell.run("/sbin/pfctl", ["-nf", tmp]).status == 0 {
                try replace(KitPaths.pfConf, with: tmp)
                _ = Shell.run("/sbin/pfctl", ["-f", KitPaths.pfConf])
            } else {
                try? fm.removeItem(atPath: tmp)
            }
        }
        try? fm.removeItem(atPath: KitPaths.anchorFile)
        try? fm.removeItem(atPath: KitPaths.libexec)
        try? fm.removeItem(atPath: KitPaths.support)
        try? fm.removeItem(atPath: KitPaths.logFile)
        _ = Shell.run("/usr/bin/dscl", [".", "-delete", "/Groups/\(KitPaths.group)"])
    }
}

final class Helper: NSObject, BubbleZipHelperProtocol {
    static func allowedSingBoxPaths() -> [String] {
        resourceDirectories().flatMap { KitPaths.singBoxCandidates(bundleResources: $0) }
    }

    /// The Resources folder of the app this helper belongs to.
    static func resourceDirectories() -> [URL] {
        var resources: [URL] = []
        // Installed by the .pkg: the app path comes from the installer's pin file.
        if let text = try? String(contentsOfFile: KitPaths.helperClientPin, encoding: .utf8),
           let app = KitPaths.readClientPin(text).app {
            resources.append(URL(fileURLWithPath: app).appendingPathComponent("Contents/Resources"))
        }
        // Registered with SMAppService: the helper lives at <App>.app/Contents/MacOS/BubbleZipHelper.
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        resources.append(exe.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources"))
        return resources
    }

    /// True when this helper was installed by the .pkg (not inside the app bundle).
    static var installedByPackage: Bool {
        URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path == KitPaths.helperInstalledBinary
    }

    /// One step at a time, in full.
    private func guarded(_ reply: @escaping (String?) -> Void, off: Bool = false, _ body: () throws -> Void) {
        do { try Root.turn.take(off: off, body); reply(nil) } catch { reply(String(describing: error)) }
    }

    func version(reply: @escaping (String) -> Void) { reply("1") }

    func install(config: Data, singBoxPath: String, reply: @escaping (String?) -> Void) {
        guarded(reply) { try Root.install(config: config, singBoxPath: singBoxPath) }
    }

    func start(config: Data, reply: @escaping (String?) -> Void) {
        guarded(reply) {
            guard FileManager.default.fileExists(atPath: KitPaths.plist) else { throw HelperError.step("The service is not installed") }
            try Root.refreshService()
            try Root.installConfig(config)
            try Root.ensureAnchorLines()
            try Root.wallUp()
            try Root.wallServiceOn()
            try Root.xraySync()
            try Root.serviceStart()
            _ = Root.waitTun(16)
        }
    }

    func stop(reply: @escaping (String?) -> Void) {
        guarded(reply, off: true) { Root.protectionOff() }
    }

    func apply(config: Data, reply: @escaping (String?) -> Void) {
        guarded(reply) {
            try Root.refreshService()
            let needsRestart = try Root.installConfig(config)
            if needsRestart, Root.serviceLoaded {
                try Root.wallServiceOn()
                try Root.xraySync()
                try Root.run("/bin/launchctl", ["kickstart", "-k", "system/\(KitPaths.label)"])
                _ = Root.waitTun(16)
            }
        }
    }

    func repairAnchor(reply: @escaping (String?) -> Void) {
        guarded(reply) {
            let repaired = try Root.ensureAnchorLines()
            if Root.serviceLoaded {
                try Root.wallUp()
                if repaired { _ = Shell.run("/sbin/pfctl", ["-F", "states"]) }
                guard Root.wallHolds() else { throw HelperError.step("The wall did not load. Nothing is protected yet.") }
            }
        }
    }

    func setDNS(servers: [String], reply: @escaping (String?) -> Void) {
        guarded(reply) {
            let valid = servers.allSatisfy { $0 == "empty" || KitConfigBuilderAccess.isIP($0) }
            guard valid, !servers.isEmpty else { throw HelperError.step("Only IP addresses are accepted") }
            try Root.backupDNS()
            let list = Shell.run("/usr/sbin/networksetup", ["-listallnetworkservices"]).output
                .split(separator: "\n").dropFirst().map(String.init).filter { !$0.hasPrefix("*") }
            for svc in list {
                _ = Shell.run("/usr/sbin/networksetup", ["-setdnsservers", svc] + servers)
            }
        }
    }

    func readLog(lines: Int, reply: @escaping (String?, String?) -> Void) {
        guard let h = FileHandle(forReadingAtPath: KitPaths.logFile) else { reply("", nil); return }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let chunk = UInt64(min(max(lines, 1), 2000) * 400)
        try? h.seek(toOffset: size > chunk ? size - chunk : 0)
        let text = String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
        reply(text.split(separator: "\n").suffix(lines).joined(separator: "\n"), nil)
    }

    func clearLog(reply: @escaping (String?) -> Void) {
        guarded(reply) {
            guard FileManager.default.fileExists(atPath: KitPaths.logFile) else { return }
            // Truncate in place: launchd keeps the file open, so it must not be replaced.
            guard truncate(KitPaths.logFile, 0) == 0 else {
                throw HelperError.step("The log could not be cleared (\(String(cString: strerror(errno))))")
            }
        }
    }

    /// Zero unless pf really uses the rules: they can be loaded while pf itself is off.
    func wallRuleCount(reply: @escaping (Int) -> Void) {
        guard Root.wallHolds() else { reply(0); return }
        let out = Shell.run("/sbin/pfctl", ["-a", KitPaths.label, "-sr"]).output
        reply(out.split(separator: "\n").count)
    }

    func disableSystemProxies(reply: @escaping (String?) -> Void) {
        guarded(reply) { try Root.disableSystemProxies() }
    }

    func stopForeignDaemon(label: String, reply: @escaping (String?) -> Void) {
        guarded(reply) { try Root.stopForeignDaemon(label) }
    }

    func setKitCommand(enabled: Bool, reply: @escaping (String?) -> Void) {
        guarded(reply) { try Root.setKitCommand(enabled: enabled) }
    }

    func installUpdate(packagePath: String, version: String, signature: String, reply: @escaping (String?) -> Void) {
        guarded(reply) { try Root.installUpdate(from: packagePath, version: version, signature: signature) }
    }

    func uninstall(reply: @escaping (String?) -> Void) {
        guarded(reply, off: true) { try Root.uninstall() }
        // A helper installed by the .pkg removes itself too, after answering.
        if Helper.installedByPackage {
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                try? FileManager.default.removeItem(atPath: KitPaths.helperDaemonPlist)
                try? FileManager.default.removeItem(atPath: KitPaths.helperClientPin)
                try? FileManager.default.removeItem(atPath: KitPaths.helperInstalledBinary)
                _ = Shell.run("/bin/launchctl", ["bootout", "system/\(KitPaths.helperLabel)"])
                exit(0)
            }
        }
    }
}

enum KitConfigBuilderAccess {
    static func isIP(_ s: String) -> Bool {
        var a4 = in_addr(), a6 = in6_addr()
        return inet_pton(AF_INET, s, &a4) == 1 || inet_pton(AF_INET6, s, &a6) == 1
    }
}

final class Delegate: NSObject, NSXPCListenerDelegate {
    /// Only the app signed by the same team (or, for unsigned dev builds, the
    /// same bundle id) may talk to the helper.
    static func clientRequirement() -> String {
        // Installed by the .pkg: only the exact app build the installer pinned.
        if let text = try? String(contentsOfFile: KitPaths.helperClientPin, encoding: .utf8) {
            let hashes = KitPaths.readClientPin(text).cdhashes
            if !hashes.isEmpty {
                let any = hashes.map { "cdhash H\"\($0)\"" }.joined(separator: " or ")
                return "identifier \"\(KitPaths.appBundleID)\" and (\(any))"
            }
        }
        var code: SecCode?
        var info: CFDictionary?
        if SecCodeCopySelf([], &code) == errSecSuccess, let code {
            var staticCode: SecStaticCode?
            if SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
               SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
               let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty {
                return "identifier \"\(KitPaths.appBundleID)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
            }
        }
        NSLog("BubbleZipHelper: unsigned build, accepting clients by bundle id only")
        return "identifier \"\(KitPaths.appBundleID)\""
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection conn: NSXPCConnection) -> Bool {
        conn.setCodeSigningRequirement(Self.clientRequirement())
        conn.exportedInterface = NSXPCInterface(with: BubbleZipHelperProtocol.self)
        conn.exportedObject = Helper()
        conn.resume()
        return true
    }
}

if CommandLine.arguments.contains("--version") {
    print("BubbleZipHelper 1")
    exit(0)
}
let delegate = Delegate()
let listener = NSXPCListener(machServiceName: KitPaths.helperLabel)
listener.delegate = delegate
listener.resume()
RunLoop.main.run()
