import CryptoKit
import Foundation

/// The "IP passport" of a connection's exit address, after the author's
/// ip-passport skill: open lookups without keys, compared field by
/// field, then a plain verdict. Every request goes through the connection
/// itself, so the user's real address is never tied to the proxy's.
///
/// The verdict is about the address, not about any account: checkers do not
/// see the account, card, age or behaviour.
public enum IPPassport {
    public enum Source: String, Codable, CaseIterable, Sendable {
        case ripeNetwork, ripePrefix, ripeWhois, ipapiIs, ip2location, proxycheck, ipquery, ipinfo, scamalytics, stopForumSpam

        public var title: String {
            switch self {
            case .ripeNetwork: "RIPEstat · route"
            case .ripePrefix: "RIPEstat · prefix"
            case .ripeWhois: "RIPEstat · WHOIS"
            case .ipapiIs: "ipapi.is"
            case .ip2location: "IP2Location"
            case .proxycheck: "proxycheck.io"
            case .ipquery: "ipquery.io"
            case .ipinfo: "ipinfo.io"
            case .scamalytics: "Scamalytics"
            case .stopForumSpam: "StopForumSpam"
            }
        }

        /// The ip is always a validated canonical address.
        public func url(_ ip: String) -> URL {
            let s: String = switch self {
            case .ripeNetwork: "https://stat.ripe.net/data/network-info/data.json?resource=\(ip)"
            case .ripePrefix: "https://stat.ripe.net/data/prefix-overview/data.json?resource=\(ip)"
            case .ripeWhois: "https://stat.ripe.net/data/whois/data.json?resource=\(ip)"
            case .ipapiIs: "https://api.ipapi.is/?q=\(ip)"
            case .ip2location: "https://api.ip2location.io/?ip=\(ip)"
            // No key: 100 lookups a day, more than the daily check needs.
            case .proxycheck: "https://proxycheck.io/v3/\(ip)"
            case .ipquery: "https://api.ipquery.io/\(ip)"
            case .ipinfo: "https://ipinfo.io/\(ip)/json"
            case .scamalytics: "https://scamalytics.com/ip/\(ip)"
            case .stopForumSpam: "https://api.stopforumspam.org/api?ip=\(ip)&json"
            }
            return URL(string: s)!
        }
    }

    /// api.ipapi.is without a parameter answers with the caller's own address.
    public static let selfLookup = URL(string: "https://api.ipapi.is/")!
    /// Asked in turn until one names the exit address: a single service that is down
    /// or over its limit must not stop the whole check.
    public static let selfLookups = [selfLookup, URL(string: "https://api.ipify.org/?format=json")!,
                                     URL(string: "https://api.ipquery.io/?format=json")!]

    // MARK: Address check (skill, step 1)

    /// The canonical form of one public IPv4 or IPv6 address, or nil for
    /// anything else (ports, URLs, names, private, loopback, link-local,
    /// multicast, documentation and other special ranges).
    public static func canonical(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 45, !s.contains("%") else { return nil }
        var v4 = in_addr()
        if inet_pton(AF_INET, s, &v4) == 1 {
            let b = withUnsafeBytes(of: v4.s_addr) { Array($0) }
            guard isGlobalV4(b) else { return nil }
            return b.map(String.init).joined(separator: ".")
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, s, &v6) == 1 {
            let b = withUnsafeBytes(of: v6) { Array($0) }
            guard isGlobalV6(b) else { return nil }
            var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &v6, &buf, socklen_t(buf.count)) != nil else { return nil }
            return String(cString: buf)
        }
        return nil
    }

    static func isGlobalV4(_ b: [UInt8]) -> Bool {
        let (a, c) = (b[0], b[1])
        if a == 0 || a == 10 || a == 127 || a >= 224 { return false }               // this, private, loopback, multicast, reserved
        if a == 100 && (64...127).contains(c) { return false }                    // CGNAT
        if a == 169 && c == 254 { return false }                                  // link-local
        if a == 172 && (16...31).contains(c) { return false }
        if a == 192 && c == 168 { return false }
        if a == 192 && c == 0 && (b[2] == 0 || b[2] == 2) { return false }       // IETF, TEST-NET-1
        if a == 198 && (c == 18 || c == 19) { return false }                      // benchmarking
        if a == 198 && c == 51 && b[2] == 100 { return false }                    // TEST-NET-2
        if a == 203 && c == 0 && b[2] == 113 { return false }                     // TEST-NET-3
        return true
    }

    static func isGlobalV6(_ b: [UInt8]) -> Bool {
        if b.allSatisfy({ $0 == 0 }) { return false }                             // unspecified
        if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return false }      // loopback
        if b[0] == 0xff { return false }                                          // multicast
        if b[0] == 0xfe && (b[1] & 0xc0) == 0x80 { return false }                // link-local
        if (b[0] & 0xfe) == 0xfc { return false }                                 // unique local
        if b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8 { return false } // documentation
        if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff { return false } // v4-mapped
        return (b[0] & 0xe0) == 0x20                                              // global unicast 2000::/3
    }

    public static func hash(_ ip: String) -> String {
        SHA256.hash(data: Data(ip.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// 185.143.0.12 → 185.143.xxx.12; IPv6 keeps only the first two groups.
    public static func masked(_ ip: String) -> String {
        let p = ip.split(separator: ".")
        if p.count == 4 { return "\(p[0]).\(p[1]).xxx.\(p[3])" }
        let g = ip.split(separator: ":", omittingEmptySubsequences: false)
        return g.prefix(2).joined(separator: ":") + ":…"
    }

    /// The exit address from api.ipapi.is (or any JSON with an "ip" field).
    public static func exitIP(from data: Data) -> String? {
        guard let v = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        return v["ip"]?.stringValue.flatMap(canonical)
    }

    // MARK: Reading the answers (skill, steps 2–4)

    public struct Row: Codable, Hashable, Sendable {
        public var source: Source
        public var country: String?
        public var city: String?
        public var asn: String?
        public var org: String?
        public var networkType: String?
        public var flags: [String] = []
        public var fraud: Int?
        public var timezone: String?
        public var leased: Bool?
        /// When the source gave this answer. Older than the report: kept from an earlier check.
        public var answered: Date?
        /// nil when the source answered; otherwise why it was skipped.
        public var skipped: String?

        public init(source: Source) { self.source = source }
    }

    /// Services that say where the address is. RIPE and StopForumSpam are not among them: they
    /// know the country the range is registered in, which for rented ranges is often another one.
    static let locators: Set<Source> = [.ipapiIs, .ip2location, .proxycheck, .ipquery, .ipinfo]

    /// Everything the verdict needs, read from the rows alone, so that a saved
    /// answer counts exactly like a new one.
    struct Facts {
        var vpnFlags: [Source] = []
        var proxyFlags: [Source] = []
        var torFlags: [Source] = []
        var compromised: [Source] = []
        var blacklisted: [Source] = []
        var hostingFlags: [Source] = []
        var mobile = false
        var fraud: Int?
        var leased = false
        var countries: [Source: String] = [:]
        var asns: [Source: String] = [:]
        var cities: [Source: String] = [:]
        var timezones: [Source: String] = [:]
        var orgs: [Source: String] = [:]

        init(_ rows: [Row]) {
            for r in rows where r.skipped == nil {
                for flag in r.flags {
                    switch flag {
                    case "VPN": vpnFlags.append(r.source)
                    case "proxy": proxyFlags.append(r.source)
                    case "Tor": torFlags.append(r.source)
                    case "compromised": compromised.append(r.source)
                    case "blacklisted", "spam": blacklisted.append(r.source)
                    case "hosting": hostingFlags.append(r.source)
                    default: break
                    }
                }
                if r.networkType == "mobile" || r.networkType == "wireless" { mobile = true }
                if r.leased == true { leased = true }
                if let v = r.fraud { fraud = v }
                if let v = r.country, !v.isEmpty, IPPassport.locators.contains(r.source) { countries[r.source] = v }
                if let v = r.asn { asns[r.source] = v }
                if let v = r.city, !v.isEmpty { cities[r.source] = v }
                if let v = r.timezone { timezones[r.source] = v }
                if let v = r.org, !v.isEmpty, r.source != .ripeWhois { orgs[r.source] = v }
            }
        }
    }

    /// "Poland" → "PL": some services name the country instead of giving its code.
    static func countryCode(_ name: String?) -> String? {
        guard let name, !name.isEmpty else { return nil }
        if name.count == 2 { return name.uppercased() }
        let english = Locale(identifier: "en_US")
        return Locale.Region.isoRegions.map(\.identifier).first {
            $0.count == 2 && english.localizedString(forRegionCode: $0)?.caseInsensitiveCompare(name) == .orderedSame
        }
    }

    static func json(_ d: Data) -> JSONValue? {
        guard let v = try? JSONDecoder().decode(JSONValue.self, from: d), case .object = v else { return nil }
        return v
    }

    static func asnDigits(_ s: String?) -> String? {
        guard let s else { return nil }
        let t = s.uppercased().hasPrefix("AS") ? String(s.dropFirst(2)) : s
        let digits = t.prefix { $0.isNumber }
        return digits.isEmpty ? nil : String(digits)
    }

    static func sameIP(_ a: String?, _ ip: String) -> Bool {
        guard let a, let c = canonical(a) else { return false }
        return c == ip
    }

    static func read(_ source: Source, _ data: Data, ip: String) -> Row {
        var row = Row(source: source)
        func skip(_ why: String) -> Row { var r = Row(source: source); r.skipped = why; return r }
        if source == .scamalytics {
            let html = String(decoding: data, as: UTF8.self)
            func grab(_ key: String) -> String? {
                guard let r = html.range(of: "\"\(key)\":\"", options: .caseInsensitive) else { return nil }
                return String(html[r.upperBound...].prefix { $0 != "\"" })
            }
            guard let score = grab("score").flatMap(Int.init) else { return skip(L("No score on the page")) }
            if let shown = grab("ip"), !sameIP(shown, ip) { return skip(L("Answered for another address")) }
            row.fraud = score
            row.networkType = L("fraud score \(score)") + (grab("risk").map { L(" · \($0.lowercased()) risk") } ?? "")
            if grab("is_blacklisted_external") == "true" || html.contains("\"is_blacklisted_external\":true") { row.flags.append("blacklisted") }
            return row
        }
        guard let v = json(data) else { return skip(L("Not a JSON answer")) }
        func mark(_ value: JSONValue?, _ flag: String) {
            if value?.boolValue == true { row.flags.append(flag) }
        }
        switch source {
        case .ripeNetwork:
            guard let d = v["data"] else { return skip(L("Empty answer")) }
            row.asn = d["asns"]?.arrayValue?.first?.stringValue ?? d["asns"]?.arrayValue?.first?.intValue.map(String.init)
            row.networkType = d["prefix"]?.stringValue.map { "prefix \($0)" }
        case .ripePrefix:
            guard let d = v["data"] else { return skip(L("Empty answer")) }
            let first = d["asns"]?.arrayValue?.first
            row.asn = first?["asn"]?.intValue.map(String.init) ?? first?["asn"]?.stringValue
            row.org = first?["holder"]?.stringValue
        case .ripeWhois:
            guard let records = v["data"]?["records"]?.arrayValue else { return skip(L("Empty answer")) }
            for rec in records {
                for item in rec.arrayValue ?? [] {
                    let key = (item["key"]?.stringValue ?? "").lowercased(), value = item["value"]?.stringValue ?? ""
                    if key == "netname", row.org == nil { row.org = value }
                    if key == "country", row.country == nil { row.country = value.uppercased() }
                    if key == "netname", value.uppercased().hasPrefix("NET-") { row.leased = true }
                    if key == "geofeed" || value.lowercased().contains("geofeed") {
                        if value.lowercased().contains("ipxo") || value.lowercased().contains("lease") { row.leased = true }
                    }
                }
            }
            if row.leased == true { row.flags.append(L("leased range")) }
        case .ipapiIs:
            guard sameIP(v["ip"]?.stringValue, ip) else { return skip(L("Answered for another address")) }
            // Two forms of the answer: nested, and a flat one (seen 2026-12-22)
            // with "asn": "AS16276 OVH SAS" and the country as a full name.
            row.country = v["location"]?["country_code"]?.stringValue?.uppercased() ?? countryCode(v["country"]?.stringValue)
            row.city = v["location"]?["city"]?.stringValue ?? v["city"]?.stringValue
            row.asn = v["asn"]?["asn"]?.intValue.map(String.init) ?? asnDigits(v["asn"]?["asn"]?.stringValue) ?? asnDigits(v["asn"]?.stringValue)
            row.org = v["company"]?["name"]?.stringValue ?? v["asn"]?["org"]?.stringValue ?? v["company"]?.stringValue
            row.networkType = v["company"]?["type"]?.stringValue
            row.timezone = v["location"]?["timezone"]?.stringValue ?? v["timezone"]?.stringValue
            if v["is_datacenter"]?.boolValue == true { row.flags.append("hosting") }
            if v["is_proxy"]?.boolValue == true { row.flags.append("proxy") }
            if v["is_vpn"]?.boolValue == true { row.flags.append("VPN") }
        case .ip2location:
            guard sameIP(v["ip"]?.stringValue, ip) else { return skip(v["error"] != nil ? L("Limit or error") : L("Answered for another address")) }
            row.country = v["country_code"]?.stringValue?.uppercased()
            row.city = v["city_name"]?.stringValue
            row.asn = asnDigits(v["asn"]?.stringValue) ?? v["asn"]?.intValue.map(String.init)
            row.org = v["as"]?.stringValue
            if v["is_proxy"]?.boolValue == true { row.flags.append("proxy") }
        case .proxycheck:
            guard let d = v[ip], let marks = d["detections"] else { return skip(L("Limit or error")) }
            row.country = d["location"]?["country_code"]?.stringValue?.uppercased()
            row.city = d["location"]?["city_name"]?.stringValue
            row.asn = asnDigits(d["network"]?["asn"]?.stringValue)
            row.org = d["network"]?["provider"]?.stringValue ?? d["network"]?["organisation"]?.stringValue
            row.networkType = d["network"]?["type"]?.stringValue?.lowercased()
            row.timezone = d["location"]?["timezone"]?.stringValue
            mark(marks["vpn"], "VPN")
            mark(marks["proxy"], "proxy")
            mark(marks["tor"], "Tor")
            mark(marks["compromised"], "compromised")
            mark(marks["hosting"], "hosting")
        case .ipquery:
            guard sameIP(v["ip"]?.stringValue, ip) else { return skip(L("Answered for another address")) }
            row.country = v["location"]?["country_code"]?.stringValue?.uppercased()
            row.city = v["location"]?["city"]?.stringValue
            row.asn = asnDigits(v["isp"]?["asn"]?.stringValue)
            row.org = v["isp"]?["org"]?.stringValue ?? v["isp"]?["isp"]?.stringValue
            row.timezone = v["location"]?["timezone"]?.stringValue
            let risk = v["risk"]
            mark(risk?["is_vpn"], "VPN")
            mark(risk?["is_proxy"], "proxy")
            mark(risk?["is_tor"], "Tor")
            mark(risk?["is_datacenter"], "hosting")
            if risk?["is_mobile"]?.boolValue == true { row.networkType = "mobile" }
        case .stopForumSpam:
            guard v["success"]?.intValue == 1, sameIP(v["ip"]?["value"]?.stringValue, ip) else { return skip(L("Limit or error")) }
            row.country = v["ip"]?["country"]?.stringValue?.uppercased()
            row.asn = v["ip"]?["asn"]?.intValue.map(String.init)
            if (v["ip"]?["appears"]?.intValue ?? 0) > 0 { row.flags.append("spam") }
        case .ipinfo:
            guard sameIP(v["ip"]?.stringValue, ip) else { return skip(L("Answered for another address")) }
            row.country = v["country"]?.stringValue?.uppercased()
            row.city = v["city"]?.stringValue
            row.asn = asnDigits(v["org"]?.stringValue)
            row.org = v["org"]?.stringValue.map { $0.split(separator: " ", maxSplits: 1).dropFirst().joined() }
            row.timezone = v["timezone"]?.stringValue
            if v["anycast"]?.boolValue == true { row.flags.append("anycast") }
        case .scamalytics:
            break
        }
        return row
    }

    // MARK: Verdict

    /// Three answers for the person: good (clean and good), with remarks, bad.
    public enum Level: String, Codable, Sendable, CaseIterable {
        case clean, good, borderline, flagged, unknown

        public var title: String {
            switch self {
            case .clean, .good: L("Good")
            case .borderline: L("Has Remarks")
            case .flagged: L("Bad")
            case .unknown: L("Could Not Check")
            }
        }

        static func of(score: Int) -> Level {
            switch score {
            case 90...: .clean
            case 75..<90: .good
            case 50..<75: .borderline
            default: .flagged
            }
        }
    }

    /// One thing the check found: what it is, what it means and how many
    /// points it took. The texts are made when shown, so they follow the language.
    public struct Finding: Codable, Hashable, Sendable, Identifiable {
        public enum Kind: String, Codable, Sendable {
            case vpnMark, proxyMark, torMark, compromised, blacklisted, fraud, noFraud, fraudLow
            case hosting, hostingExpected, home, mobile, leased, country, network, city, noMarks
        }
        public var kind: Kind
        public var detail: String = ""
        public var cost: Int = 0
        public var id: String { kind.rawValue }

        public var title: String {
            switch kind {
            case .vpnMark: L("Marked as VPN: \(detail)")
            case .proxyMark: L("Marked as proxy: \(detail)")
            case .torMark: L("Marked as Tor: \(detail)")
            case .compromised: L("Marked as a hacked device: \(detail)")
            case .blacklisted: L("On a blacklist: \(detail)")
            case .fraud: L("Fraud risk \(detail) of 100")
            case .fraudLow: L("Low fraud risk: \(detail) of 100")
            case .noFraud: L("Fraud risk is unknown")
            case .hosting: L("Server address, not a home one")
            case .hostingExpected: L("Server address")
            case .home: L("No signs of a server address")
            case .mobile: L("Mobile network")
            case .leased: L("Rented address range")
            case .country: L("Country differs: \(detail)")
            case .network: L("Provider differs between databases")
            case .city: L("City differs between databases")
            case .noMarks: L("Not marked as proxy or VPN")
            }
        }

        public var meaning: String {
            switch kind {
            case .vpnMark: L("Sites can see that this is a VPN. Some ask for a captcha or a code, some refuse to work.")
            case .proxyMark: L("Sites can see that this is a proxy. Banks, shops and ad services may ask for more checks.")
            case .torMark: L("Many sites block such addresses completely.")
            case .compromised: L("The address was seen in attacks. Better ask the seller for another one.")
            case .blacklisted: L("Spam or abuse came from this address before. Sign-ups and mail may be refused.")
            case .fraud: L("Anti-fraud services distrust this address: payments and new accounts may be declined.")
            case .fraudLow: L("Anti-fraud services have no complaints.")
            case .noFraud: L("Scamalytics did not answer. Check again later.")
            case .hosting: L("Ordinary people do not go online from data centres, so some sites are stricter with it.")
            case .hostingExpected: L("Normal for a VPN: its servers are always in data centres.")
            case .home: L("The databases do not list it as a data centre.")
            case .mobile: L("Sites usually trust mobile addresses.")
            case .leased: L("The provider rents these addresses from another one. Databases may describe them in different ways.")
            case .country: L("Sites may show another country’s language, prices or restrictions.")
            case .network: L("Usually the address changed hands recently and not every database knows it yet.")
            case .city: L("This is common and hurts nothing.")
            case .noMarks: L("The databases that answered see an ordinary address.")
            }
        }
    }

    /// Whether a well-known site opens through the connection.
    public struct SiteCheck: Codable, Hashable, Sendable, Identifiable {
        public var name: String
        /// Milliseconds to the answer; nil when the site did not answer.
        public var ms: Int?
        /// An HTTP error the site answered with (403: it refuses a robot or the address).
        public var httpError: Int?
        public var id: String { name }
        public init(name: String, ms: Int?, httpError: Int? = nil) { self.name = name; self.ms = ms; self.httpError = httpError }
    }

    public static let sites: [(name: String, url: URL)] = [
        ("Google", URL(string: "https://www.google.com/generate_204")!),
        ("YouTube", URL(string: "https://www.youtube.com/generate_204")!),
        ("Telegram", URL(string: "https://telegram.org/")!),
        ("ChatGPT", URL(string: "https://chatgpt.com/")!),
        ("Claude", URL(string: "https://claude.ai/")!),
        ("Instagram", URL(string: "https://www.instagram.com/")!),
    ]

    public struct Report: Codable, Hashable, Sendable {
        public var date: Date
        /// Only the masked address and a hash are kept, never the address itself.
        public var maskedIP: String
        public var ipHash: String
        public var level: Level
        public var score: Int?
        /// Worst first.
        public var findings: [Finding]
        public var rows: [Row]
        public var fraudScore: Int?
        public var country: String?
        public var city: String?
        public var provider: String?
        /// The time zone of the address ("Europe/Paris").
        public var timezone: String?
        public var sites: [SiteCheck] = []
        public var warningDismissed = false
        /// When the exit address was last seen unchanged.
        public var confirmed: Date?
        /// The rules the score was counted by; a report of older rules is counted again from its rows.
        public var formula: Int?

        /// Sources without which the score can still change: the ones that take points most often.
        public var missingKeySources: [Source] {
            rows.filter { $0.skipped != nil && IPPassport.keySources.contains($0.source) }.map(\.source)
        }

        public var isFresh: Bool { Date().timeIntervalSince(date) < IPPassport.fullCheckEvery }

        public var summary: String {
            switch level {
            case .clean, .good: L("The address is good: sites see an ordinary visitor.")
            case .borderline: L("The address works, but some sites may ask for extra checks. The reasons are below.")
            case .flagged: L("Sites distrust this address: expect captchas, codes and refusals. Better replace it.")
            case .unknown: L("Too few services answered, so there is no verdict. This does not mean the address is good. Check again later.")
            }
        }
    }

    /// Full lookup at most once a day per address (re-check after a day and
    /// after any change; the free limits are 100 to 1 000 a day).
    public static let fullCheckEvery: TimeInterval = 24 * 3600
    /// The exit address itself is re-read every 30 minutes (one request), so a
    /// rotating proxy gets a new passport as soon as its address changes.
    public static let exitCheckEvery: TimeInterval = 30 * 60

    public static let formula = 2
    static let keySources: Set<Source> = [.ip2location, .proxycheck, .ipquery, .scamalytics]
    /// An answer about the same address may stand in for a service that is silent now.
    public static let keepAnswers: TimeInterval = 7 * 24 * 3600

    /// The score is 100 minus the cost of every finding, so each lost point has
    /// a reason on screen. `expectHosting`: VPN servers live in data centres,
    /// so that alone costs nothing; a VPN mark still does.
    ///
    /// `previous`: an earlier report. If it is about the same address, its answers stand in for
    /// services that did not answer this time, so a silent service does not move the score.
    public static func evaluate(ip: String, answers: [Source: Data], failures: [Source: String] = [:],
                                previous: Report? = nil, expectHosting: Bool = false, now: Date = Date()) -> Report {
        let same = previous.flatMap { $0.ipHash == hash(ip) ? $0 : nil }
        let rows = Source.allCases.map { source -> Row in
            var row = Row(source: source)
            if let d = answers[source] { row = read(source, d, ip: ip) } else { row.skipped = failures[source] ?? L("No answer") }
            if row.skipped == nil { row.answered = now; return row }
            guard let same, var kept = same.rows.first(where: { $0.source == source }), kept.skipped == nil else { return row }
            let date = kept.answered ?? same.date
            guard now.timeIntervalSince(date) < keepAnswers else { return row }
            kept.answered = date
            if source == .scamalytics, kept.fraud == nil { kept.fraud = same.fraudScore }
            return kept
        }
        return verdict(rows, maskedIP: masked(ip), ipHash: hash(ip), expectHosting: expectHosting, date: now)
    }

    /// A saved report counted by the current rules, from the answers it holds.
    public static func rescored(_ old: Report, expectHosting: Bool) -> Report {
        guard old.formula != formula else { return old }
        var rows = old.rows
        for i in rows.indices where rows[i].source == .scamalytics && rows[i].skipped == nil && rows[i].fraud == nil { rows[i].fraud = old.fraudScore }
        var new = verdict(rows, maskedIP: old.maskedIP, ipHash: old.ipHash, expectHosting: expectHosting, date: old.date)
        new.sites = old.sites
        new.warningDismissed = old.warningDismissed
        new.confirmed = old.confirmed
        new.timezone = new.timezone ?? old.timezone
        return new
    }

    private static func verdict(_ rows: [Row], maskedIP: String, ipHash: String, expectHosting: Bool, date: Date) -> Report {
        let f = Facts(rows)
        let answered = Set(rows.filter { $0.skipped == nil }.map(\.source))
        // The services that can tell a proxy, a VPN or a data centre at all.
        let judges = answered.intersection([.ip2location, .proxycheck, .ipquery])

        func majority(_ m: [Source: String]) -> (value: String?, outliers: Int) {
            let counts = Dictionary(grouping: m.values, by: { $0 }).mapValues(\.count)
            guard let top = counts.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) else { return (nil, 0) }
            return (top.key, m.count - top.value)
        }
        func names(_ s: [Source]) -> String { s.map(\.title).joined(separator: ", ") }
        let country = majority(f.countries), asn = majority(f.asns), city = majority(f.cities)

        var out: [Finding] = []
        func add(_ kind: Finding.Kind, _ detail: String = "", cost: Int = 0) { out.append(Finding(kind: kind, detail: detail, cost: cost)) }
        if !f.vpnFlags.isEmpty { add(.vpnMark, names(f.vpnFlags), cost: f.vpnFlags.count > 1 ? 45 : 30) }
        if !f.proxyFlags.isEmpty { add(.proxyMark, names(f.proxyFlags), cost: f.proxyFlags.count > 1 ? 55 : 30) }
        if !f.torFlags.isEmpty { add(.torMark, names(f.torFlags), cost: 60) }
        if !f.compromised.isEmpty { add(.compromised, names(f.compromised), cost: 40) }
        if !f.blacklisted.isEmpty { add(.blacklisted, names(f.blacklisted), cost: 30) }
        if let s = f.fraud {
            if s >= 11 { add(.fraud, String(s), cost: s < 26 ? 26 : min(s + 10, 60)) } else { add(.fraudLow, String(s)) }
        } else { add(.noFraud) }
        if !f.hostingFlags.isEmpty {
            // A rented range is often marked by fresh databases only.
            if expectHosting { add(.hostingExpected) } else { add(.hosting, cost: f.leased && f.hostingFlags.count == 1 ? 10 : 26) }
        } else if f.mobile { add(.mobile) } else if !judges.isEmpty { add(.home) }
        if f.leased { add(.leased, cost: 5) }
        if country.outliers > 0 { add(.country, Set(f.countries.values).sorted().joined(separator: ", "), 
            // One odd database is common; no agreement at all is not.
            cost: country.outliers * 2 < f.countries.count ? 10 : 26) }
        if asn.outliers > 0 { add(.network, cost: 10) }
        if city.outliers > 0 { add(.city, cost: 3) }
        if f.vpnFlags.isEmpty && f.proxyFlags.isEmpty && f.torFlags.isEmpty && !judges.isEmpty { add(.noMarks) }
        // Stable order: the heaviest first, then as added.
        out = out.enumerated().sorted { ($1.element.cost, $0.offset) < ($0.element.cost, $1.offset) }.map(\.element)

        let score = max(0, 100 - out.map(\.cost).reduce(0, +))
        let known = answered.count >= 4 && !judges.isEmpty
        return Report(date: date, maskedIP: maskedIP, ipHash: ipHash,
                      level: known ? Level.of(score: score) : .unknown, score: known ? score : nil,
                      findings: known ? out : [], rows: rows, fraudScore: f.fraud,
                      country: country.value, city: city.value,
                      provider: f.orgs[.ipinfo] ?? f.orgs[.proxycheck] ?? f.orgs.sorted { $0.key.rawValue < $1.key.rawValue }.first?.value,
                      timezone: majority(f.timezones).value, formula: formula)
    }
}
