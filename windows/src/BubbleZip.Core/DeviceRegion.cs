using System.Globalization;

namespace BubbleZip.Core;

/// <summary>Names of countries and languages. regions.tsv is exported from macOS, so both apps say the same.</summary>
public static class Regions
{
    sealed record Region(string Language, string English, string Russian);

    static readonly Dictionary<string, Region> Countries = [];
    static readonly Dictionary<string, (string English, string Russian)> Languages = [];

    static Regions()
    {
        using var stream = typeof(Regions).Assembly.GetManifestResourceStream("regions.tsv")!;
        using var reader = new StreamReader(stream);
        while (reader.ReadLine() is { } line)
            switch (line.Split('\t'))
            {
                case ["R", var code, var language, var en, var ru]: Countries[code] = new(language, en, ru); break;
                case ["L", var code, var en, var ru]: Languages[code] = (en, ru); break;
            }
    }

    static string Pick(string en, string ru) => Localizer.Language == AppLanguage.Ru ? ru : en;

    public static string CountryName(string code) =>
        Countries.TryGetValue(code.ToUpperInvariant(), out var r) ? Pick(r.English, r.Russian) : code;

    public static string LanguageName(string code) =>
        Languages.TryGetValue(code.ToLowerInvariant(), out var l) ? Pick(l.English, l.Russian) : code;

    /// <summary>The main language of a country; null when unknown.</summary>
    public static string? MainLanguage(string country) =>
        Countries.TryGetValue(country.ToUpperInvariant(), out var r) && r.Language.Length > 0 ? r.Language : null;

    /// <summary>"Poland" → "PL": some services name the country instead of giving its code.</summary>
    public static string? Code(string? name) => string.IsNullOrEmpty(name) ? null
        : name.Length == 2 ? name.ToUpperInvariant()
        : Countries.FirstOrDefault(c => c.Value.English.Equals(name, StringComparison.OrdinalIgnoreCase)).Key;
}

/// <summary>
/// What apps and sites can read from the PC itself: time zone, region and language. A proxy does
/// not change them, so they are compared with the country of its address. Nothing here asks the
/// network or changes a setting.
/// </summary>
public sealed record DeviceRegion(TimeZoneInfo Zone, string? Region, string? Language)
{
    public enum RowKind { TimeZone, Region, Language }
    public enum Verdict { Same, Differs, Unknown }
    public sealed record Row(RowKind Kind, string Device, string Address, Verdict Verdict);

    public static DeviceRegion Current
    {
        get
        {
            TimeZoneInfo.ClearCachedData();
            string? region = null;
            try { region = new RegionInfo(CultureInfo.InstalledUICulture.Name).TwoLetterISORegionName; } catch (ArgumentException) { }
            // The region the user picked in Windows settings, not the one of the interface language.
            if (OperatingSystem.IsWindows() && Microsoft.Win32.Registry.GetValue(@"HKEY_CURRENT_USER\Control Panel\International\Geo", "Name", null) is string { Length: 2 } picked)
                region = picked;
            // On Linux it is the country of the formats, which the settings keep apart from the language.
            if (OperatingSystem.IsLinux())
                region = LocaleCountry(new[] { "LC_ALL", "LC_TIME", "LC_MONETARY", "LANG" }.Select(Environment.GetEnvironmentVariable).FirstOrDefault(v => !string.IsNullOrEmpty(v)));
            return new(TimeZoneInfo.Local, region, CultureInfo.InstalledUICulture.Name.Length == 0 ? null : CultureInfo.InstalledUICulture.TwoLetterISOLanguageName);
        }
    }

    /// <summary>`de_DE.UTF-8` gives `DE`; `C.UTF-8` has no country.</summary>
    internal static string? LocaleCountry(string? locale) => locale?.Split('.', '@')[0].Split('_') is [_, { Length: 2 } country] ? country : null;

    /// <summary>Compare with the address. Zones count as equal when their clocks agree.</summary>
    public IReadOnlyList<Row> Rows(string? country, string? timezone, DateTimeOffset? at = null)
    {
        var now = at ?? DateTimeOffset.UtcNow;
        var there = timezone is not null && TimeZoneInfo.TryFindSystemTimeZoneById(timezone, out var z) ? z : null;
        var expected = country is null ? null : Regions.MainLanguage(country);
        static Verdict Judge(bool known, bool same) => !known ? Verdict.Unknown : same ? Verdict.Same : Verdict.Differs;
        return
        [
            new(RowKind.TimeZone, ZoneName(Zone, now), there is null ? L("unknown") : ZoneName(there, now), Judge(there is not null, there is not null && SameClock(Zone, there, now))),
            new(RowKind.Region, Region is null ? L("unknown") : Regions.CountryName(Region), country is null ? L("unknown") : Regions.CountryName(country),
                Judge(Region is not null && country is not null, string.Equals(Region, country, StringComparison.OrdinalIgnoreCase))),
            new(RowKind.Language, Language is null ? L("unknown") : Regions.LanguageName(Language), expected is null ? L("unknown") : Regions.LanguageName(expected),
                Judge(Language is not null && expected is not null, Language == expected)),
        ];
    }

    /// <summary>Same offset now and in half a year, so summer time is taken into account.</summary>
    public static bool SameClock(TimeZoneInfo a, TimeZoneInfo b, DateTimeOffset now) =>
        a.GetUtcOffset(now) == b.GetUtcOffset(now) && a.GetUtcOffset(now.AddDays(182)) == b.GetUtcOffset(now.AddDays(182));

    /// <summary>`Europe/Berlin (GMT+1)`</summary>
    public static string ZoneName(TimeZoneInfo zone, DateTimeOffset now)
    {
        var id = zone.HasIanaId ? zone.Id : TimeZoneInfo.TryConvertWindowsIdToIanaId(zone.Id, out var iana) ? iana : zone.Id;
        var offset = zone.GetUtcOffset(now);
        var minutes = Math.Abs(offset.Minutes);
        return $"{id} (GMT{(offset < TimeSpan.Zero ? "−" : "+")}{Math.Abs(offset.Hours)}{(minutes == 0 ? "" : $":{minutes:00}")})";
    }
}
