import CryptoKit
import Foundation

/// The "IP passport" of a connection's exit address, after the author's
/// ip-passport skill: eight open lookups without keys, compared field by
/// field, then a plain verdict. Every request goes through the connection
/// itself, so the user's real address is never tied to the proxy's.
///
/// The verdict is about the address, not about any account: checkers do not
/// see the account, card, age or behaviour.
public enum IPPassport {
    public enum Source: String, Codable, CaseIterable, Sendable {
        case ripeNetwork, ripePrefix, ripeWhois, ipapiIs, ip2location, ipApi, ipinfo, scamalytics

        public var title: String {
            switch self {
            case .ripeNetwork: "RIPEstat · route"
            case .ripePrefix: "RIPEstat · prefix"
            case .ripeWhois: "RIPEstat · WHOIS"
            case .ipapiIs: "ipapi.is"
            case .ip2location: "IP2Location"
            case .ipApi: "ip-api.com"
            case .ipinfo: "ipinfo.io"
            case .scamalytics: "Scamalytics"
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
            // Free access is HTTP only; the request still goes through the connection.
            case .ipApi: "http://ip-api.com/json/\(ip)?fields=status,query,country,countryCode,city,isp,org,as,hosting,proxy,mobile"
            case .ipinfo: "https://ipinfo.io/\(ip)/json"
            case .scamalytics: "https://scamalytics.com/ip/\(ip)"
            }
            return URL(string: s)!
        }
    }

    /// api.ipapi.is without a parameter answers with the caller's own address.
    public static let selfLookup = URL(string: "https://api.ipapi.is/")!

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
        /// nil when the source answered; otherwise why it was skipped.
        public var skipped: String?

        public init(source: Source) { self.source = source }
    }

    struct Facts {
        var proxyFlags: [Source] = []
        var hostingFlags: [Source] = []
        var mobile = false
        var fraud: Int?
        var fraudWholeCompany = false
        var leased = false
        var prefix: String?
        var countries: [Source: String] = [:]
        var asns: [Source: String] = [:]
        var cities: [Source: String] = [:]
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

    static func read(_ source: Source, _ data: Data, ip: String, facts f: inout Facts) -> Row {
        var row = Row(source: source)
        func skip(_ why: String) -> Row { var r = Row(source: source); r.skipped = why; return r }
        if source == .scamalytics {
            let html = String(decoding: data, as: UTF8.self)
            func grab(_ key: String) -> String? {
                guard let r = html.range(of: "\"\(key)\":\"", options: .caseInsensitive) else { return nil }
                return String(html[r.upperBound...].prefix { $0 != "\"" })
            }
            guard let score = grab("score").flatMap(Int.init) else { return skip("No score on the page") }
            if let shown = grab("ip"), !sameIP(shown, ip) { return skip("Answered for another address") }
            f.fraud = score
            f.fraudWholeCompany = html.localizedCaseInsensitiveContains("visibility")
            row.networkType = "fraud score \(score)" + (grab("risk").map { " · \($0.lowercased()) risk" } ?? "")
            if grab("is_blacklisted_external") == "true" || html.contains("\"is_blacklisted_external\":true") { row.flags.append("blacklisted") }
            return row
        }
        guard let v = json(data) else { return skip("Not a JSON answer") }
        switch source {
        case .ripeNetwork:
            guard let d = v["data"] else { return skip("Empty answer") }
            f.prefix = d["prefix"]?.stringValue
            row.asn = d["asns"]?.arrayValue?.first?.stringValue ?? d["asns"]?.arrayValue?.first?.intValue.map(String.init)
            row.networkType = f.prefix.map { "prefix \($0)" }
        case .ripePrefix:
            guard let d = v["data"] else { return skip("Empty answer") }
            let first = d["asns"]?.arrayValue?.first
            row.asn = first?["asn"]?.intValue.map(String.init) ?? first?["asn"]?.stringValue
            row.org = first?["holder"]?.stringValue
        case .ripeWhois:
            guard let records = v["data"]?["records"]?.arrayValue else { return skip("Empty answer") }
            for rec in records {
                for item in rec.arrayValue ?? [] {
                    let key = (item["key"]?.stringValue ?? "").lowercased(), value = item["value"]?.stringValue ?? ""
                    if key == "netname", row.org == nil { row.org = value }
                    if key == "country", row.country == nil { row.country = value.uppercased() }
                    if key == "netname", value.uppercased().hasPrefix("NET-") { f.leased = true }
                    if key == "geofeed" || value.lowercased().contains("geofeed") {
                        if value.lowercased().contains("ipxo") || value.lowercased().contains("lease") { f.leased = true }
                    }
                }
            }
            if f.leased { row.flags.append("leased range") }
        case .ipapiIs:
            guard sameIP(v["ip"]?.stringValue, ip) else { return skip("Answered for another address") }
            row.country = v["location"]?["country_code"]?.stringValue?.uppercased()
            row.city = v["location"]?["city"]?.stringValue
            row.asn = v["asn"]?["asn"]?.intValue.map(String.init) ?? v["asn"]?["asn"]?.stringValue
            row.org = v["company"]?["name"]?.stringValue ?? v["asn"]?["org"]?.stringValue
            row.networkType = v["company"]?["type"]?.stringValue
            // Not in the free answer (checked 2026-12-14); used when present.
            if v["is_datacenter"]?.boolValue == true { row.flags.append("datacenter"); f.hostingFlags.append(source) }
            if v["is_proxy"]?.boolValue == true || v["is_vpn"]?.boolValue == true { row.flags.append("proxy"); f.proxyFlags.append(source) }
        case .ip2location:
            guard sameIP(v["ip"]?.stringValue, ip) else { return skip(v["error"] != nil ? "Limit or error" : "Answered for another address") }
            row.country = v["country_code"]?.stringValue?.uppercased()
            row.city = v["city_name"]?.stringValue
            row.asn = asnDigits(v["asn"]?.stringValue) ?? v["asn"]?.intValue.map(String.init)
            row.org = v["as"]?.stringValue
            if v["is_proxy"]?.boolValue == true { row.flags.append("proxy"); f.proxyFlags.append(source) }
        case .ipApi:
            guard v["status"]?.stringValue == "success", sameIP(v["query"]?.stringValue, ip) else { return skip("Error or another address") }
            row.country = v["countryCode"]?.stringValue?.uppercased()
            row.city = v["city"]?.stringValue
            row.asn = asnDigits(v["as"]?.stringValue)
            row.org = v["isp"]?.stringValue
            var type: [String] = []
            if v["hosting"]?.boolValue == true { row.flags.append("hosting"); f.hostingFlags.append(source); type.append("hosting") }
            if v["proxy"]?.boolValue == true { row.flags.append("proxy"); f.proxyFlags.append(source) }
            if v["mobile"]?.boolValue == true { f.mobile = true; type.append("mobile") }
            if !type.isEmpty { row.networkType = type.joined(separator: ", ") }
        case .ipinfo:
            guard sameIP(v["ip"]?.stringValue, ip) else { return skip("Answered for another address") }
            row.country = v["country"]?.stringValue?.uppercased()
            row.city = v["city"]?.stringValue
            row.asn = asnDigits(v["org"]?.stringValue)
            row.org = v["org"]?.stringValue.map { $0.split(separator: " ", maxSplits: 1).dropFirst().joined() }
            if v["anycast"]?.boolValue == true { row.flags.append("anycast") }
        case .scamalytics:
            break
        }
        if let c = row.country, !c.isEmpty { f.countries[source] = c }
        if let a = row.asn { f.asns[source] = a }
        if let c = row.city, !c.isEmpty { f.cities[source] = c }
        return row
    }

    // MARK: Verdict (skill, steps 5–6)

    /// clean → green, good → blue, borderline → yellow, flagged → red, unknown → gray.
    public enum Level: String, Codable, Sendable, CaseIterable {
        case clean, good, borderline, flagged, unknown

        public var title: String {
            switch self {
            case .clean: "Clean"
            case .good: "Good"
            case .borderline: "Borderline"
            case .flagged: "Flagged"
            case .unknown: "Not checked"
            }
        }
        var band: ClosedRange<Int> {
            switch self {
            case .clean: 90...100
            case .good: 75...89
            case .borderline: 50...74
            case .flagged: 0...49
            case .unknown: 0...100
            }
        }
    }

    public struct Report: Codable, Hashable, Sendable {
        public var date: Date
        /// Only the masked address and a hash are kept, never the address itself.
        public var maskedIP: String
        public var ipHash: String
        public var level: Level
        public var score: Int?
        public var summary: String
        public var notes: [String]
        public var rows: [Row]
        public var fraudScore: Int?
        public var warningDismissed = false
        /// When the exit address was last seen unchanged.
        public var confirmed: Date?

        public var isFresh: Bool { Date().timeIntervalSince(date) < IPPassport.fullCheckEvery }
    }

    /// Full lookup at most once a day per address (the skill: re-check after a
    /// day and after any change; ip2location's free limit is 1 000 a day).
    public static let fullCheckEvery: TimeInterval = 24 * 3600
    /// The exit address itself is re-read every 30 minutes (one request), so a
    /// rotating proxy gets a new passport as soon as its address changes.
    public static let exitCheckEvery: TimeInterval = 30 * 60

    /// `expectHosting`: VPN servers live in data centres, so a hosting flag is
    /// normal for them and is not held against the address.
    public static func evaluate(ip: String, answers: [Source: Data], failures: [Source: String] = [:],
                               expectHosting: Bool = false, now: Date = Date()) -> Report {
        var f = Facts()
        var rows: [Row] = []
        for source in Source.allCases {
            if let d = answers[source] {
                rows.append(read(source, d, ip: ip, facts: &f))
            } else {
                var r = Row(source: source)
                r.skipped = failures[source] ?? "No answer"
                rows.append(r)
            }
        }
        let answered = rows.filter { $0.skipped == nil }.count
        var notes: [String] = []

        func majority(_ m: [Source: String]) -> (value: String?, outliers: Int) {
            let counts = Dictionary(grouping: m.values, by: { $0 }).mapValues(\.count)
            guard let top = counts.max(by: { $0.value < $1.value }) else { return (nil, 0) }
            return (top.key, m.count - top.value)
        }
        let country = majority(f.countries), asn = majority(f.asns), city = majority(f.cities)

        let hostingCounts = !expectHosting && !f.hostingFlags.isEmpty
        // A leased range is often marked hosting by fresh databases only (skill note).
        let hostingIsLeaseOnly = hostingCounts && f.leased && f.hostingFlags == [.ipApi]

        if !f.proxyFlags.isEmpty { notes.append("Marked as proxy or VPN by \(f.proxyFlags.map(\.title).joined(separator: ", ")).") }
        if hostingCounts { notes.append("Marked as hosting by \(f.hostingFlags.map(\.title).joined(separator: ", "))\(hostingIsLeaseOnly ? " (a leased range: fresh databases often do this)" : "").") }
        if expectHosting && !f.hostingFlags.isEmpty { notes.append("Hosting network, as expected for a VPN server.") }
        if f.leased && !hostingIsLeaseOnly { notes.append("The range is leased from another provider.") }
        if country.outliers > 0 { notes.append("Country differs between sources (\(Set(f.countries.values).sorted().joined(separator: ", ")))." ) }
        if asn.outliers > 0 { notes.append("Network (ASN) differs between sources.") }
        if city.outliers > 0 { notes.append("City differs between sources: databases drift.") }
        if let s = f.fraud { notes.append("Scamalytics fraud score \(s)\(f.fraudWholeCompany ? " (may be for the whole provider)" : "").") }
        else { notes.append("No fraud score: Scamalytics did not answer.") }
        if f.mobile { notes.append("Mobile network.") }

        var score = 100
        score -= min(f.proxyFlags.count * 30, 45)
        if hostingCounts { score -= hostingIsLeaseOnly ? 10 : 25 }
        score -= Int((Double(f.fraud ?? 0) * 0.5).rounded())
        if country.outliers > 0 { score -= 15 }
        if asn.outliers > 0 { score -= 10 }
        if city.outliers > 0 { score -= 3 }
        if f.fraud == nil { score -= 5 }

        let level: Level
        let fraud = f.fraud ?? 0
        let wideCountryMismatch = country.outliers > 1 || (country.outliers == 1 && f.countries.count <= 2)
        let wideASNMismatch = asn.outliers > 1 || (asn.outliers == 1 && f.asns.count <= 2)
        if answered < 3 {
            level = .unknown
        } else if !f.proxyFlags.isEmpty || (hostingCounts && !hostingIsLeaseOnly) || fraud >= 35
                    || wideCountryMismatch || wideASNMismatch {
            level = .flagged
        } else if fraud >= 11 || country.outliers > 0 || asn.outliers > 0 || hostingIsLeaseOnly {
            level = .borderline
        } else if city.outliers > 0 || f.fraud == nil || f.leased {
            level = .good
        } else {
            level = .clean
        }
        let band = level.band
        let finalScore: Int? = level == .unknown ? nil : min(max(score, band.lowerBound), band.upperBound)

        let summary: String = switch level {
        case .clean: "Clean: no proxy or hosting flags, the sources agree on country and network, fraud score is low."
        case .good: "Good: no flags, with small differences between the databases."
        case .borderline: "Borderline: some sources disagree or the fraud score is medium. Databases drift; check again tomorrow."
        case .flagged: "Flagged: the address is marked as proxy or hosting, or has a high fraud score. Sites may treat it with suspicion."
        case .unknown: "Not enough sources answered to judge this address."
        }
        return Report(date: now, maskedIP: masked(ip), ipHash: hash(ip), level: level, score: finalScore,
                      summary: summary, notes: notes, rows: rows, fraudScore: f.fraud)
    }
}
