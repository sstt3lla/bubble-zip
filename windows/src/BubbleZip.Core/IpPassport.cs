using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Serialization;

namespace BubbleZip.Core;

/// <summary>
/// The "IP passport" of a connection's exit address: open lookups without keys, compared field by
/// field, then a plain verdict. Every request goes through the connection itself, so the user's
/// real address is never tied to the proxy's. Port of IPPassport.swift: the same rules, the same points.
/// </summary>
public static class IpPassport
{
    public enum Source { RipeNetwork, RipePrefix, RipeWhois, IpapiIs, Ip2location, Proxycheck, Ipquery, Ipinfo, Scamalytics, StopForumSpam }

    public static readonly Source[] Sources = Enum.GetValues<Source>();

    public static string Title(this Source s) => s switch
    {
        Source.RipeNetwork => "RIPEstat · route",
        Source.RipePrefix => "RIPEstat · prefix",
        Source.RipeWhois => "RIPEstat · WHOIS",
        Source.IpapiIs => "ipapi.is",
        Source.Ip2location => "IP2Location",
        Source.Proxycheck => "proxycheck.io",
        Source.Ipquery => "ipquery.io",
        Source.Ipinfo => "ipinfo.io",
        Source.Scamalytics => "Scamalytics",
        _ => "StopForumSpam",
    };

    /// <summary>The ip is always a validated canonical address.</summary>
    public static string Url(this Source s, string ip) => s switch
    {
        Source.RipeNetwork => $"https://stat.ripe.net/data/network-info/data.json?resource={ip}",
        Source.RipePrefix => $"https://stat.ripe.net/data/prefix-overview/data.json?resource={ip}",
        Source.RipeWhois => $"https://stat.ripe.net/data/whois/data.json?resource={ip}",
        Source.IpapiIs => $"https://api.ipapi.is/?q={ip}",
        Source.Ip2location => $"https://api.ip2location.io/?ip={ip}",
        // No key: 100 lookups a day, more than the daily check needs.
        Source.Proxycheck => $"https://proxycheck.io/v3/{ip}",
        Source.Ipquery => $"https://api.ipquery.io/{ip}",
        Source.Ipinfo => $"https://ipinfo.io/{ip}/json",
        Source.Scamalytics => $"https://scamalytics.com/ip/{ip}",
        _ => $"https://api.stopforumspam.org/api?ip={ip}&json",
    };

    /// <summary>Asked in turn, through the connection, until one names the exit address: a single service
    /// that is down or over its limit must not stop the whole check.</summary>
    public static readonly string[] SelfLookups = ["https://api.ipapi.is/", "https://api.ipify.org/?format=json", "https://api.ipquery.io/?format=json"];

    // MARK: address check

    /// <summary>The canonical form of one public IPv4 or IPv6 address, or null for anything else (ports, URLs,
    /// names, private, loopback, link-local, multicast, documentation and other special ranges).</summary>
    public static string? Canonical(string raw)
    {
        var s = raw.Trim();
        if (s.Length is 0 or > 45) return null;
        if (!s.Contains(':'))
        {
            if (KitConfigBuilder.HostCidr(s) is null) return null;
            return IsGlobalV4(s.Split('.').Select(byte.Parse).ToArray()) ? s : null;
        }
        if (s.IndexOfAny(['%', '[', '/']) >= 0 || !IPAddress.TryParse(s, out var a) || a.AddressFamily != AddressFamily.InterNetworkV6) return null;
        return IsGlobalV6(a.GetAddressBytes()) ? a.ToString() : null;
    }

    static bool IsGlobalV4(byte[] b) => (b[0], b[1], b[2]) switch
    {
        (0 or 10 or 127 or >= 224, _, _) => false,                      // this, private, loopback, multicast, reserved
        (100, >= 64 and <= 127, _) => false,                            // CGNAT
        (169, 254, _) => false,                                         // link-local
        (172, >= 16 and <= 31, _) or (192, 168, _) => false,
        (192, 0, 0 or 2) or (198, 51, 100) or (203, 0, 113) => false,   // IETF, documentation
        (198, 18 or 19, _) => false,                                    // benchmarking
        _ => true,
    };

    // Global unicast 2000::/3 without documentation 2001:db8::/32. Every other special range is outside it.
    static bool IsGlobalV6(byte[] b) => (b[0] & 0xe0) == 0x20 && !(b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8);

    public static string Hash(string ip) => Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(ip)))[..24];

    /// <summary>185.143.0.12 → 185.143.xxx.12; IPv6 keeps only the first two groups.</summary>
    public static string Masked(string ip) => ip.Split('.') is [var a, var b, _, var d]
        ? $"{a}.{b}.xxx.{d}" : string.Join(':', ip.Split(':').Take(2)) + ":…";

    /// <summary>The exit address from any JSON with an "ip" field.</summary>
    public static string? ExitIp(byte[] data) => Json(data)?["ip"]?.Str is { } ip ? Canonical(ip) : null;

    // MARK: reading the answers

    public sealed record Row
    {
        public required Source Source { get; init; }
        public string? Country { get; set; }
        public string? City { get; set; }
        public string? Asn { get; set; }
        public string? Org { get; set; }
        public string? NetworkType { get; set; }
        public List<string> Flags { get; init; } = [];
        public int? Fraud { get; set; }
        public string? Timezone { get; set; }
        public bool? Leased { get; set; }
        /// <summary>When the source gave this answer. Older than the report: kept from an earlier check.</summary>
        public DateTimeOffset? Answered { get; set; }
        /// <summary>Null when the source answered; otherwise why it was skipped.</summary>
        public string? Skipped { get; set; }
    }

    /// <summary>Services that say where the address is. RIPE and StopForumSpam are not among them: they
    /// know the country the range is registered in, which for rented ranges is often another one.</summary>
    static readonly Source[] Locators = [Source.IpapiIs, Source.Ip2location, Source.Proxycheck, Source.Ipquery, Source.Ipinfo];

    /// <summary>Everything the verdict needs, read from the rows alone, so that a saved
    /// answer counts exactly like a new one.</summary>
    internal sealed class Facts
    {
        public readonly List<Source> Vpn = [], Proxy = [], Tor = [], Compromised = [], Blacklisted = [], Hosting = [];
        public readonly bool Mobile, Leased;
        public readonly int? Fraud;
        public readonly Dictionary<Source, string> Countries = [], Asns = [], Cities = [], Timezones = [], Orgs = [];

        public Facts(IEnumerable<Row> rows)
        {
            foreach (var r in rows.Where(r => r.Skipped is null))
            {
                foreach (var flag in r.Flags)
                    (flag switch
                    {
                        "VPN" => Vpn, "proxy" => Proxy, "Tor" => Tor, "compromised" => Compromised,
                        "blacklisted" or "spam" => Blacklisted, "hosting" => Hosting, _ => null,
                    })?.Add(r.Source);
                Mobile |= r.NetworkType is "mobile" or "wireless";
                Leased |= r.Leased == true;
                Fraud = r.Fraud ?? Fraud;
                if (!string.IsNullOrEmpty(r.Country) && Locators.Contains(r.Source)) Countries[r.Source] = r.Country;
                if (r.Asn is not null) Asns[r.Source] = r.Asn;
                if (!string.IsNullOrEmpty(r.City)) Cities[r.Source] = r.City;
                if (r.Timezone is not null) Timezones[r.Source] = r.Timezone;
                if (!string.IsNullOrEmpty(r.Org) && r.Source != Source.RipeWhois) Orgs[r.Source] = r.Org;
            }
        }
    }

    static JsonValue? Json(byte[] d) => JsonValue.TryParse(Encoding.UTF8.GetString(d)) is { Fields: not null } v ? v : null;

    static string? AsnDigits(string? s)
    {
        if (s is null) return null;
        var digits = string.Concat((s.StartsWith("AS", StringComparison.OrdinalIgnoreCase) ? s[2..] : s).TakeWhile(char.IsAsciiDigit));
        return digits.Length == 0 ? null : digits;
    }

    /// <summary>A number that some services send as text.</summary>
    static string? Asn(JsonValue? v) => v?.Int?.ToString() ?? AsnDigits(v?.Str);

    static bool SameIp(JsonValue? v, string ip) => v?.Str is { } s && Canonical(s) == ip;

    internal static Row Read(Source source, byte[] data, string ip)
    {
        var row = new Row { Source = source };
        Row Skip(string why) => new() { Source = source, Skipped = why };
        void Mark(JsonValue? value, string flag) { if (value?.Bool == true) row.Flags.Add(flag); }

        if (source == Source.Scamalytics)
        {
            var html = Encoding.UTF8.GetString(data);
            string? Grab(string key)
            {
                var start = html.IndexOf($"\"{key}\":\"", StringComparison.OrdinalIgnoreCase);
                return start < 0 ? null : string.Concat(html.Skip(start + key.Length + 4).TakeWhile(c => c != '"'));
            }
            if (!int.TryParse(Grab("score"), out var score)) return Skip(L("No score on the page"));
            if (Grab("ip") is { } shown && Canonical(shown) != ip) return Skip(L("Answered for another address"));
            row.Fraud = score;
            row.NetworkType = LF($"fraud score {score}") + (Grab("risk") is { } risk ? LF($" · {risk.ToLowerInvariant()} risk") : "");
            if (Grab("is_blacklisted_external") == "true" || html.Contains("\"is_blacklisted_external\":true")) row.Flags.Add("blacklisted");
            return row;
        }

        if (Json(data) is not { } v) return Skip(L("Not a JSON answer"));
        switch (source)
        {
            case Source.RipeNetwork:
            {
                if (v["data"] is not { } d) return Skip(L("Empty answer"));
                row.Asn = Asn(d["asns"]?.Items?.FirstOrDefault());
                row.NetworkType = d["prefix"]?.Str is { } prefix ? $"prefix {prefix}" : null;
                break;
            }
            case Source.RipePrefix:
            {
                if (v["data"] is not { } d) return Skip(L("Empty answer"));
                var first = d["asns"]?.Items?.FirstOrDefault();
                row.Asn = Asn(first?["asn"]);
                row.Org = first?["holder"]?.Str;
                break;
            }
            case Source.RipeWhois:
            {
                if (v["data"]?["records"]?.Items is not { } records) return Skip(L("Empty answer"));
                foreach (var item in records.SelectMany(r => r.Items ?? []))
                {
                    string key = (item["key"]?.Str ?? "").ToLowerInvariant(), value = item["value"]?.Str ?? "", lower = value.ToLowerInvariant();
                    if (key == "netname")
                    {
                        row.Org ??= value;
                        if (lower.StartsWith("net-", StringComparison.Ordinal)) row.Leased = true;
                    }
                    if (key == "country") row.Country ??= value.ToUpperInvariant();
                    if ((key == "geofeed" || lower.Contains("geofeed")) && (lower.Contains("ipxo") || lower.Contains("lease"))) row.Leased = true;
                }
                if (row.Leased == true) row.Flags.Add(L("leased range"));
                break;
            }
            case Source.IpapiIs:
                if (!SameIp(v["ip"], ip)) return Skip(L("Answered for another address"));
                // Two forms of the answer: nested, and a flat one with "asn": "AS16276 OVH SAS"
                // and the country as a full name.
                row.Country = v["location"]?["country_code"]?.Str?.ToUpperInvariant() ?? Regions.Code(v["country"]?.Str);
                row.City = v["location"]?["city"]?.Str ?? v["city"]?.Str;
                row.Asn = Asn(v["asn"]?["asn"]) ?? AsnDigits(v["asn"]?.Str);
                row.Org = v["company"]?["name"]?.Str ?? v["asn"]?["org"]?.Str ?? v["company"]?.Str;
                row.NetworkType = v["company"]?["type"]?.Str;
                row.Timezone = v["location"]?["timezone"]?.Str ?? v["timezone"]?.Str;
                Mark(v["is_datacenter"], "hosting");
                Mark(v["is_proxy"], "proxy");
                Mark(v["is_vpn"], "VPN");
                break;
            case Source.Ip2location:
                if (!SameIp(v["ip"], ip)) return Skip(v["error"] is not null ? L("Limit or error") : L("Answered for another address"));
                row.Country = v["country_code"]?.Str?.ToUpperInvariant();
                row.City = v["city_name"]?.Str;
                row.Asn = Asn(v["asn"]);
                row.Org = v["as"]?.Str;
                Mark(v["is_proxy"], "proxy");
                break;
            case Source.Proxycheck:
            {
                if (v[ip] is not { } d || d["detections"] is not { } marks) return Skip(L("Limit or error"));
                row.Country = d["location"]?["country_code"]?.Str?.ToUpperInvariant();
                row.City = d["location"]?["city_name"]?.Str;
                row.Asn = AsnDigits(d["network"]?["asn"]?.Str);
                row.Org = d["network"]?["provider"]?.Str ?? d["network"]?["organisation"]?.Str;
                row.NetworkType = d["network"]?["type"]?.Str?.ToLowerInvariant();
                row.Timezone = d["location"]?["timezone"]?.Str;
                Mark(marks["vpn"], "VPN");
                Mark(marks["proxy"], "proxy");
                Mark(marks["tor"], "Tor");
                Mark(marks["compromised"], "compromised");
                Mark(marks["hosting"], "hosting");
                break;
            }
            case Source.Ipquery:
            {
                if (!SameIp(v["ip"], ip)) return Skip(L("Answered for another address"));
                row.Country = v["location"]?["country_code"]?.Str?.ToUpperInvariant();
                row.City = v["location"]?["city"]?.Str;
                row.Asn = AsnDigits(v["isp"]?["asn"]?.Str);
                row.Org = v["isp"]?["org"]?.Str ?? v["isp"]?["isp"]?.Str;
                row.Timezone = v["location"]?["timezone"]?.Str;
                var risk = v["risk"];
                Mark(risk?["is_vpn"], "VPN");
                Mark(risk?["is_proxy"], "proxy");
                Mark(risk?["is_tor"], "Tor");
                Mark(risk?["is_datacenter"], "hosting");
                if (risk?["is_mobile"]?.Bool == true) row.NetworkType = "mobile";
                break;
            }
            case Source.StopForumSpam:
                if (v["success"]?.Int != 1 || !SameIp(v["ip"]?["value"], ip)) return Skip(L("Limit or error"));
                row.Country = v["ip"]?["country"]?.Str?.ToUpperInvariant();
                row.Asn = v["ip"]?["asn"]?.Int?.ToString();
                if (v["ip"]?["appears"]?.Int > 0) row.Flags.Add("spam");
                break;
            case Source.Ipinfo:
                if (!SameIp(v["ip"], ip)) return Skip(L("Answered for another address"));
                row.Country = v["country"]?.Str?.ToUpperInvariant();
                row.City = v["city"]?.Str;
                row.Asn = AsnDigits(v["org"]?.Str);
                row.Org = v["org"]?.Str is { } org ? (org.IndexOf(' ') is >= 0 and var space ? org[(space + 1)..] : "") : null;
                row.Timezone = v["timezone"]?.Str;
                Mark(v["anycast"], "anycast");
                break;
        }
        return row;
    }

    // MARK: verdict

    /// <summary>Three answers for the person: good (clean and good), with remarks, bad.</summary>
    public enum Level { Clean, Good, Borderline, Flagged, Unknown }

    public static string Title(this Level level) => level switch
    {
        Level.Clean or Level.Good => L("Good"),
        Level.Borderline => L("Has Remarks"),
        Level.Flagged => L("Bad"),
        _ => L("Could Not Check"),
    };

    static Level LevelOf(int score) => score switch { >= 90 => Level.Clean, >= 75 => Level.Good, >= 50 => Level.Borderline, _ => Level.Flagged };

    public enum FindingKind
    {
        VpnMark, ProxyMark, TorMark, Compromised, Blacklisted, Fraud, NoFraud, FraudLow,
        Hosting, HostingExpected, Home, Mobile, Leased, Country, Network, City, NoMarks,
    }

    /// <summary>One thing the check found: what it is, what it means and how many points it took.
    /// The texts are made when shown, so they follow the language.</summary>
    public sealed record Finding(FindingKind Kind, string Detail = "", int Cost = 0)
    {
        [JsonIgnore]
        public string Title => Kind switch
        {
            FindingKind.VpnMark => LF($"Marked as VPN: {Detail}"),
            FindingKind.ProxyMark => LF($"Marked as proxy: {Detail}"),
            FindingKind.TorMark => LF($"Marked as Tor: {Detail}"),
            FindingKind.Compromised => LF($"Marked as a hacked device: {Detail}"),
            FindingKind.Blacklisted => LF($"On a blacklist: {Detail}"),
            FindingKind.Fraud => LF($"Fraud risk {Detail} of 100"),
            FindingKind.FraudLow => LF($"Low fraud risk: {Detail} of 100"),
            FindingKind.NoFraud => L("Fraud risk is unknown"),
            FindingKind.Hosting => L("Server address, not a home one"),
            FindingKind.HostingExpected => L("Server address"),
            FindingKind.Home => L("No signs of a server address"),
            FindingKind.Mobile => L("Mobile network"),
            FindingKind.Leased => L("Rented address range"),
            FindingKind.Country => LF($"Country differs: {Detail}"),
            FindingKind.Network => L("Provider differs between databases"),
            FindingKind.City => L("City differs between databases"),
            _ => L("Not marked as proxy or VPN"),
        };

        [JsonIgnore]
        public string Meaning => Kind switch
        {
            FindingKind.VpnMark => L("Sites can see that this is a VPN. Some ask for a captcha or a code, some refuse to work."),
            FindingKind.ProxyMark => L("Sites can see that this is a proxy. Banks, shops and ad services may ask for more checks."),
            FindingKind.TorMark => L("Many sites block such addresses completely."),
            FindingKind.Compromised => L("The address was seen in attacks. Better ask the seller for another one."),
            FindingKind.Blacklisted => L("Spam or abuse came from this address before. Sign-ups and mail may be refused."),
            FindingKind.Fraud => L("Anti-fraud services distrust this address: payments and new accounts may be declined."),
            FindingKind.FraudLow => L("Anti-fraud services have no complaints."),
            FindingKind.NoFraud => L("Scamalytics did not answer. Check again later."),
            FindingKind.Hosting => L("Ordinary people do not go online from data centres, so some sites are stricter with it."),
            FindingKind.HostingExpected => L("Normal for a VPN: its servers are always in data centres."),
            FindingKind.Home => L("The databases do not list it as a data centre."),
            FindingKind.Mobile => L("Sites usually trust mobile addresses."),
            FindingKind.Leased => L("The provider rents these addresses from another one. Databases may describe them in different ways."),
            FindingKind.Country => L("Sites may show another country’s language, prices or restrictions."),
            FindingKind.Network => L("Usually the address changed hands recently and not every database knows it yet."),
            FindingKind.City => L("This is common and hurts nothing."),
            _ => L("The databases that answered see an ordinary address."),
        };
    }

    /// <summary>Whether a well-known site opens through the connection. Ms is null when it did not answer;
    /// HttpError is what it answered with (403: it refuses a robot or the address).</summary>
    public sealed record SiteCheck(string Name, int? Ms, int? HttpError = null);

    public static readonly (string Name, string Url)[] Sites =
    [
        ("Google", "https://www.google.com/generate_204"),
        ("YouTube", "https://www.youtube.com/generate_204"),
        ("Telegram", "https://telegram.org/"),
        ("ChatGPT", "https://chatgpt.com/"),
        ("Claude", "https://claude.ai/"),
        ("Instagram", "https://www.instagram.com/"),
    ];

    public sealed record Report
    {
        public DateTimeOffset Date { get; init; }
        /// <summary>Only the masked address and a hash are kept, never the address itself.</summary>
        public string MaskedIp { get; init; } = "";
        public string IpHash { get; init; } = "";
        public Level Level { get; init; } = Level.Unknown;
        public int? Score { get; init; }
        /// <summary>Worst first.</summary>
        public List<Finding> Findings { get; init; } = [];
        public List<Row> Rows { get; init; } = [];
        public int? FraudScore { get; init; }
        public string? Country { get; init; }
        public string? City { get; init; }
        public string? Provider { get; init; }
        /// <summary>The time zone of the address ("Europe/Paris").</summary>
        public string? Timezone { get; init; }
        public List<SiteCheck> Sites { get; set; } = [];
        public bool WarningDismissed { get; set; }
        /// <summary>When the exit address was last seen unchanged.</summary>
        public DateTimeOffset? Confirmed { get; set; }
        /// <summary>The rules the score was counted by; a report of older rules is counted again from its rows.</summary>
        public int? Formula { get; init; }

        /// <summary>Sources without which the score can still change: the ones that take points most often.</summary>
        [JsonIgnore] public List<Source> MissingKeySources => Rows.Where(r => r.Skipped is not null && KeySources.Contains(r.Source)).Select(r => r.Source).ToList();
        [JsonIgnore] public bool IsFresh => DateTimeOffset.Now - Date < FullCheckEvery;

        [JsonIgnore]
        public string Summary => Level switch
        {
            Level.Clean or Level.Good => L("The address is good: sites see an ordinary visitor."),
            Level.Borderline => L("The address works, but some sites may ask for extra checks. The reasons are below."),
            Level.Flagged => L("Sites distrust this address: expect captchas, codes and refusals. Better replace it."),
            _ => L("Too few services answered, so there is no verdict. This does not mean the address is good. Check again later."),
        };
    }

    /// <summary>Full lookup at most once a day per address (the free limits are 100 to 1 000 a day).</summary>
    public static readonly TimeSpan FullCheckEvery = TimeSpan.FromDays(1);
    /// <summary>The exit address itself is re-read every 30 minutes (one request), so a
    /// rotating proxy gets a new passport as soon as its address changes.</summary>
    public static readonly TimeSpan ExitCheckEvery = TimeSpan.FromMinutes(30);

    public const int Formula = 2;
    static readonly Source[] KeySources = [Source.Ip2location, Source.Proxycheck, Source.Ipquery, Source.Scamalytics];
    /// <summary>An answer about the same address may stand in for a service that is silent now.</summary>
    static readonly TimeSpan KeepAnswers = TimeSpan.FromDays(7);

    /// <summary>
    /// The score is 100 minus the cost of every finding, so each lost point has a reason on screen.
    /// `expectHosting`: VPN servers live in data centres, so that alone costs nothing; a VPN mark still does.
    /// `previous`: an earlier report. If it is about the same address, its answers stand in for
    /// services that did not answer this time, so a silent service does not move the score.
    /// </summary>
    public static Report Evaluate(string ip, IReadOnlyDictionary<Source, byte[]> answers, IReadOnlyDictionary<Source, string>? failures = null,
        Report? previous = null, bool expectHosting = false, DateTimeOffset? at = null)
    {
        var now = at ?? DateTimeOffset.Now;
        var same = previous?.IpHash == Hash(ip) ? previous : null;
        var rows = Sources.Select(source =>
        {
            var row = answers.TryGetValue(source, out var d) ? Read(source, d, ip)
                : new Row { Source = source, Skipped = failures?.GetValueOrDefault(source) ?? L("No answer") };
            if (row.Skipped is null) { row.Answered = now; return row; }
            if (same?.Rows.FirstOrDefault(r => r.Source == source && r.Skipped is null) is not { } kept) return row;
            var date = kept.Answered ?? same.Date;
            if (now - date >= KeepAnswers) return row;
            return kept with { Answered = date, Fraud = kept.Fraud ?? (source == Source.Scamalytics ? same.FraudScore : null) };
        }).ToList();
        return Verdict(rows, Masked(ip), Hash(ip), expectHosting, now);
    }

    /// <summary>A saved report counted by the current rules, from the answers it holds.</summary>
    public static Report Rescored(Report old, bool expectHosting)
    {
        if (old.Formula == Formula) return old;
        var rows = old.Rows.Select(r => r.Source == Source.Scamalytics && r.Skipped is null && r.Fraud is null ? r with { Fraud = old.FraudScore } : r).ToList();
        var fresh = Verdict(rows, old.MaskedIp, old.IpHash, expectHosting, old.Date);
        return fresh with { Sites = old.Sites, WarningDismissed = old.WarningDismissed, Confirmed = old.Confirmed, Timezone = fresh.Timezone ?? old.Timezone };
    }

    static (string? Value, int Outliers) Majority(Dictionary<Source, string> m)
    {
        if (m.Count == 0) return (null, 0);
        var top = m.Values.GroupBy(v => v).OrderByDescending(g => g.Count()).ThenBy(g => g.Key, StringComparer.Ordinal).First();
        return (top.Key, m.Count - top.Count());
    }

    static Report Verdict(List<Row> rows, string maskedIp, string ipHash, bool expectHosting, DateTimeOffset date)
    {
        var f = new Facts(rows);
        var answered = rows.Where(r => r.Skipped is null).Select(r => r.Source).ToHashSet();
        // The services that can tell a proxy, a VPN or a data centre at all.
        var judged = answered.Overlaps([Source.Ip2location, Source.Proxycheck, Source.Ipquery]);
        var (country, asn, city) = (Majority(f.Countries), Majority(f.Asns), Majority(f.Cities));

        var found = new List<Finding>();
        void Add(FindingKind kind, string detail = "", int cost = 0) => found.Add(new(kind, detail, cost));
        void Marks(FindingKind kind, List<Source> by, int one, int several)
        {
            if (by.Count > 0) Add(kind, string.Join(", ", by.Select(s => s.Title())), by.Count > 1 ? several : one);
        }
        Marks(FindingKind.VpnMark, f.Vpn, 30, 45);
        Marks(FindingKind.ProxyMark, f.Proxy, 30, 55);
        Marks(FindingKind.TorMark, f.Tor, 60, 60);
        Marks(FindingKind.Compromised, f.Compromised, 40, 40);
        Marks(FindingKind.Blacklisted, f.Blacklisted, 30, 30);
        if (f.Fraud is not { } fraud) Add(FindingKind.NoFraud);
        else if (fraud < 11) Add(FindingKind.FraudLow, fraud.ToString());
        else Add(FindingKind.Fraud, fraud.ToString(), fraud < 26 ? 26 : Math.Min(fraud + 10, 60));
        if (f.Hosting.Count > 0)
        {
            // A rented range is often marked by fresh databases only.
            if (expectHosting) Add(FindingKind.HostingExpected);
            else Add(FindingKind.Hosting, cost: f.Leased && f.Hosting.Count == 1 ? 10 : 26);
        }
        else if (f.Mobile) Add(FindingKind.Mobile);
        else if (judged) Add(FindingKind.Home);
        if (f.Leased) Add(FindingKind.Leased, cost: 5);
        // One odd database is common; no agreement at all is not.
        if (country.Outliers > 0)
            Add(FindingKind.Country, string.Join(", ", f.Countries.Values.Distinct().Order(StringComparer.Ordinal)), country.Outliers * 2 < f.Countries.Count ? 10 : 26);
        if (asn.Outliers > 0) Add(FindingKind.Network, cost: 10);
        if (city.Outliers > 0) Add(FindingKind.City, cost: 3);
        if (f.Vpn.Count + f.Proxy.Count + f.Tor.Count == 0 && judged) Add(FindingKind.NoMarks);
        found = found.OrderByDescending(x => x.Cost).ToList(); // stable: the heaviest first, then as added

        var score = Math.Max(0, 100 - found.Sum(x => x.Cost));
        var known = answered.Count >= 4 && judged;
        return new Report
        {
            Date = date, MaskedIp = maskedIp, IpHash = ipHash,
            Level = known ? LevelOf(score) : Level.Unknown, Score = known ? score : null,
            Findings = known ? found : [], Rows = rows, FraudScore = f.Fraud,
            Country = country.Value, City = city.Value,
            Provider = f.Orgs.GetValueOrDefault(Source.Ipinfo) ?? f.Orgs.GetValueOrDefault(Source.Proxycheck)
                ?? f.Orgs.OrderBy(x => x.Key.ToString(), StringComparer.OrdinalIgnoreCase).Select(x => x.Value).FirstOrDefault(),
            Timezone = Majority(f.Timezones).Value, Formula = Formula,
        };
    }
}
