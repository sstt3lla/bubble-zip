using System.Text;
using System.Text.Json;
using BubbleZip.Core;
using static BubbleZip.Core.IpPassport;

namespace BubbleZip.Tests;

/// <summary>The same examples and the same points as the Mac app's IPPassportTests.</summary>
public class PassportTests
{
    const string Ip = "185.143.0.12";

    static Dictionary<Source, byte[]> Answers(string ip = Ip, bool hosting = false, bool proxy = false, bool vpn = false, bool spam = false, int score = 3, string ipinfoCountry = "FR")
    {
        static JsonValue O(params (string, JsonValue?)[] fields) => JsonValue.Obj(fields);
        return new Dictionary<Source, JsonValue>
        {
            [Source.RipeNetwork] = O(("data", O(("prefix", "185.143.0.0/22"), ("asns", JsonValue.Arr("12876"))))),
            [Source.RipePrefix] = O(("data", O(("asns", JsonValue.Arr(O(("asn", 12876), ("holder", "Example"))))))),
            [Source.RipeWhois] = Whois("EXAMPLE-FR", "FR"),
            [Source.IpapiIs] = O(("ip", ip), ("location", O(("country_code", "FR"), ("city", "Paris"))), ("asn", O(("asn", 12876)))),
            [Source.Ip2location] = O(("ip", ip), ("country_code", "FR"), ("city_name", "Paris"), ("asn", "12876"), ("is_proxy", proxy)),
            [Source.Proxycheck] = O(("status", "ok"), (ip, O(
                ("network", O(("asn", "AS12876"), ("provider", "Example"), ("type", "Residential"))),
                ("location", O(("country_code", "FR"), ("city_name", "Paris"), ("timezone", "Europe/Paris"))),
                ("detections", O(("vpn", false), ("proxy", proxy), ("tor", false), ("hosting", hosting)))))),
            [Source.Ipquery] = O(("ip", ip), ("isp", O(("asn", "AS12876"), ("org", "Example"))),
                ("location", O(("country_code", "FR"), ("city", "Paris"), ("timezone", "Europe/Paris"))),
                ("risk", O(("is_vpn", vpn), ("is_proxy", false), ("is_tor", false), ("is_datacenter", hosting), ("is_mobile", false)))),
            [Source.StopForumSpam] = O(("success", 1), ("ip", O(("value", ip), ("appears", spam ? 1 : 0), ("asn", 12876), ("country", "fr")))),
            [Source.Ipinfo] = O(("ip", ip), ("country", ipinfoCountry), ("city", "Paris"), ("org", "AS12876 Example")),
            [Source.Scamalytics] = O(("ip", ip), ("score", score.ToString()), ("risk", "low")),
        }.ToDictionary(x => x.Key, x => x.Value.Encode(pretty: false));
    }

    static JsonValue Whois(string name, string country) => JsonValue.Obj(("data", JsonValue.Obj(("records", JsonValue.Arr(JsonValue.Arr(
        JsonValue.Obj(("key", "netname"), ("value", name)), JsonValue.Obj(("key", "country"), ("value", country))))))));

    [Theory]
    [InlineData("1.1.1.1", "1.1.1.1")]
    [InlineData("2606:4700:4700::1111", "2606:4700:4700::1111")]
    [InlineData("10.0.0.1", null)]
    [InlineData("192.168.1.1", null)]
    [InlineData("127.0.0.1", null)]
    [InlineData("169.254.1.1", null)]
    [InlineData("100.64.0.1", null)]
    [InlineData("224.0.0.1", null)]
    [InlineData("203.0.113.5", null)]
    [InlineData("1.1.1.1:80", null)]
    [InlineData("http://1.1.1.1", null)]
    [InlineData("example.com", null)]
    [InlineData("1.1.1.0/24", null)]
    [InlineData("fe80::1%en0", null)]
    [InlineData("::1", null)]
    [InlineData("::ffff:1.1.1.1", null)]
    [InlineData("2001:db8::1", null)]
    [InlineData("fd00::1", null)]
    public void OnlyPublicAddresses(string raw, string? expected) => Assert.Equal(expected, Canonical(raw));

    [Fact]
    public void Verdicts()
    {
        var clean = Evaluate(Ip, Answers());
        Assert.Equal((Level.Clean, 100, "185.143.xxx.12", "Europe/Paris"), (clean.Level, clean.Score!.Value, clean.MaskedIp, clean.Timezone));
        Assert.Equal(Level.Borderline, Evaluate(Ip, Answers(hosting: true)).Level);
        // A VPN server is expected to be in a data centre.
        Assert.Equal(Level.Clean, Evaluate(Ip, Answers(hosting: true), expectHosting: true).Level);
        Assert.Equal(Level.Flagged, Evaluate(Ip, Answers(proxy: true)).Level);
        Assert.Equal(Level.Borderline, Evaluate(Ip, Answers(score: 20)).Level);
        Assert.Equal(Level.Flagged, Evaluate(Ip, Answers(score: 50)).Level);
        Assert.Equal(90, Evaluate(Ip, Answers(ipinfoCountry: "DE")).Score);
        Assert.Equal(Level.Unknown, Evaluate(Ip, new Dictionary<Source, byte[]>()).Level);
    }

    /// <summary>Every lost point is named, and a VPN mark is always shown and never "good".</summary>
    [Fact]
    public void EveryMinusIsExplained()
    {
        foreach (var a in new[] { Answers(), Answers(vpn: true), Answers(hosting: true, proxy: true, vpn: true, spam: true, score: 80), Answers(ipinfoCountry: "DE") })
        {
            var r = Evaluate(Ip, a);
            Assert.Equal(Math.Max(0, 100 - r.Findings.Sum(f => f.Cost)), r.Score);
            Assert.All(r.Findings, f => Assert.True(f.Title.Length > 0 && f.Meaning.Length > 0));
        }
        var marked = Evaluate(Ip, Answers(vpn: true), expectHosting: true);
        Assert.Equal(Level.Borderline, marked.Level);
        Assert.Contains(marked.Findings, f => f.Kind == IpPassport.FindingKind.VpnMark && f.Cost > 0);
        Assert.Equal(Level.Borderline, Evaluate(Ip, Answers(spam: true)).Level);
    }

    [Fact]
    public void FlatIpapiAnswerAndRegistrationCountry()
    {
        var row = Read(Source.IpapiIs, Encoding.UTF8.GetBytes(
            """{"ip":"185.143.0.12","company":"OVH SAS","asn":"AS16276 OVH SAS","city":"Gravelines","country":"France","timezone":"Europe/Paris"}"""), Ip);
        Assert.Equal(("16276", "OVH SAS", "FR", "Europe/Paris"), (row.Asn, row.Org, row.Country, row.Timezone));
        var a = Answers();
        a[Source.RipeWhois] = Whois("EXAMPLE", "SC").Encode();
        Assert.Equal(100, Evaluate(Ip, a).Score);
    }

    [Fact]
    public void ASilentServiceKeepsTheScore()
    {
        var now = DateTimeOffset.Now;
        var full = Evaluate(Ip, Answers(proxy: true, score: 20), at: now);
        var less = Answers(proxy: true, score: 20);
        less.Remove(Source.Proxycheck);
        less.Remove(Source.Scamalytics);
        var kept = Evaluate(Ip, less, previous: full, at: now.AddDays(2));
        Assert.Equal(full.Score, kept.Score);
        Assert.Equal(now, kept.Rows.Single(r => r.Source == Source.Proxycheck).Answered);
        Assert.NotEqual(full.Score, Evaluate(Ip, less, at: now.AddDays(2)).Score);
        // Not forever, and never for another address.
        Assert.NotEqual(full.Score, Evaluate(Ip, less, previous: full, at: now.AddDays(8)).Score);
        Assert.Equal(Level.Unknown, Evaluate("185.143.0.13", new Dictionary<Source, byte[]>(), previous: full).Level);
    }

    [Fact]
    public void OldAndForeignAnswers()
    {
        var fresh = Evaluate(Ip, Answers(ipinfoCountry: "DE"));
        Assert.Equal(fresh.Score, Rescored(fresh with { Formula = null, Score = 60, Level = Level.Borderline }, false).Score);
        var other = Answers("185.143.0.99", hosting: true, proxy: true);
        foreach (var s in new[] { Source.RipeNetwork, Source.RipePrefix, Source.RipeWhois }) other.Remove(s);
        var r = Evaluate(Ip, other);
        Assert.Equal(Level.Unknown, r.Level);
        Assert.True(r.Rows.Count(x => x.Skipped is null) <= 1);
    }

    [Fact]
    public void ReportKeepsNoAddressAndSurvivesSaving()
    {
        var text = JsonSerializer.Serialize(Evaluate(Ip, Answers()));
        Assert.DoesNotContain(Ip, text);
        Assert.Equal(text, JsonSerializer.Serialize(JsonSerializer.Deserialize<Report>(text)));
    }

    [Fact]
    public void DeviceAgainstAddress()
    {
        var device = new DeviceRegion(TimeZoneInfo.FindSystemTimeZoneById("Europe/Berlin"), "DE", "de");
        var at = new DateTimeOffset(2026, 12, 26, 0, 0, 0, TimeSpan.Zero);
        var rows = device.Rows("FR", "Europe/Paris", at);
        Assert.Equal([DeviceRegion.Verdict.Same, DeviceRegion.Verdict.Differs, DeviceRegion.Verdict.Differs], rows.Select(r => r.Verdict));
        Assert.Equal("Europe/Berlin (GMT+1)", rows[0].Device);
        Assert.Equal("France", rows[1].Address);
        Assert.All(device.Rows(null, null, at), r => Assert.Equal(DeviceRegion.Verdict.Unknown, r.Verdict));
        Assert.Equal("Asia/Kolkata (GMT+5:30)", DeviceRegion.ZoneName(TimeZoneInfo.FindSystemTimeZoneById("Asia/Kolkata"), at));
        // A Linux without a chosen language (`C.UTF-8`) has none to show; everywhere else there is one.
        var none = OperatingSystem.IsLinux() && System.Globalization.CultureInfo.InstalledUICulture.Name.Length == 0;
        Assert.Equal(none, DeviceRegion.Current.Language is null);
    }
}
