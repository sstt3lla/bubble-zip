using System.Globalization;
using System.Net;
using System.Text.RegularExpressions;

namespace BubbleZip.Core;

/// <summary>An installed app the person can add to a rule.</summary>
public sealed record AppTarget(string Path, string Name)
{
    public bool Running { get; init; }

    /// <summary>Folders with programs of many makers: a rule for one of them must not take the neighbours along.</summary>
    static readonly string[] Shared =
    [
        "windows", "system32", "syswow64", "program files", "program files (x86)", "programs", "desktop", "downloads", "local", "roaming", "appdata", "programdata", "users", "bin", "windowsapps",
    ];

    /// <summary>What a rule for this app matches: every program in its folder (browsers and Electron apps start
    /// several). An app that lies in a shared folder is matched by its own file alone.</summary>
    public string[] RuleValues
    {
        get
        {
            if (Path.StartsWith('/')) return LinuxValues(Path);
            var cut = Path.LastIndexOf('\\');
            if (cut < 3) return [Path];
            var folder = Path[..cut];
            var name = folder[(folder.LastIndexOf('\\') + 1)..].ToLowerInvariant();
            // Chrome\Application, Discord\app-1.0.9: the version folder changes with every update.
            if ((name == "application" || Regex.IsMatch(name, @"\A(app-)?\d+(\.\d+)+\z")) && folder.LastIndexOf('\\') is > 3 and var up)
            {
                folder = folder[..up];
                name = folder[(folder.LastIndexOf('\\') + 1)..].ToLowerInvariant();
            }
            // Microsoft Store: ...\WindowsApps\Name_1.2.3.0_x64__publisher\...
            var store = Regex.Match(Path, @"\A(.*\\WindowsApps\\)([^\\_]+)_[^\\]*__([^\\_]+)\\", RegexOptions.IgnoreCase);
            if (store.Success) return [$@"^(?i){Escape(store.Groups[1].Value)}{Escape(store.Groups[2].Value)}_[^\\]*__{Escape(store.Groups[3].Value)}\\"];
            return Shared.Contains(name) || folder.Length < 4 ? [Path] : [$@"^(?i){Escape(folder)}\\"];
        }
    }

    /// <summary>On Linux a program with a folder of its own (/opt/google/chrome, /snap/firefox/123) is matched by the folder,
    /// one from /usr/bin and its like by its own file.</summary>
    static string[] LinuxValues(string path)
    {
        if (Regex.Match(path, @"\A/snap/([^/]+)/[^/]+/") is { Success: true } snap) return [$"^/snap/{Escape(snap.Groups[1].Value)}/"];
        var own = Regex.Match(path, @"\A(/opt/[^/]+/|/usr/(lib|lib64|libexec|share)/[^/]+/)");
        return own.Success && !own.Value.Contains("-linux-gnu", StringComparison.Ordinal) ? [$"^{Escape(own.Value)}"] : [path];
    }

    /// <summary>Escapes for a regular expression both Go (sing-box) and .NET read alike.</summary>
    internal static string Escape(string s) => string.Concat(s.Select(c => @"\.+*?()|[]{}^$".Contains(c) ? "\\" + c : c.ToString()));

    internal static string Unescape(string s) => Regex.Replace(s, @"\\(.)", "$1");

    /// <summary>How a rule's value reads in the list: the program or folder, not the pattern.</summary>
    public static string Label(string value)
    {
        if (value.TrimStart('^').StartsWith('/'))
        {
            var file = (value.StartsWith('^') ? Unescape(value[1..]) : value).TrimEnd('$', '/');
            return file[(file.LastIndexOf('/') + 1)..];
        }
        if (!value.StartsWith('^') && !value.Contains('\\')) return value;
        var plain = value;
        if (plain.StartsWith('^'))
        {
            var store = Regex.Match(plain, @"WindowsApps\\\\(.+?)_\[");
            if (store.Success) return Unescape(store.Groups[1].Value);
            plain = Unescape(plain[1..].Replace("(?i)", "", StringComparison.Ordinal));
        }
        plain = plain.TrimEnd('\\', '$');
        return plain[(plain.LastIndexOf('\\') + 1)..];
    }
}

/// <summary>What a rule value may be, shared by the rule editor and the agent API.</summary>
public static partial class RuleValidation
{
    [GeneratedRegex(@"\Ageo(site|ip):[a-z0-9!@._-]+\z")] private static partial Regex Database();
    [GeneratedRegex(@"\A[a-z0-9*]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+\z")] private static partial Regex Domain();
    [GeneratedRegex(@"\Ageoip:[a-z0-9_-]+\z")] private static partial Regex Country();

    public static bool IsValid(string raw, MatchKind kind)
    {
        var v = raw.Trim();
        if (v.Length == 0 || v.Contains('\n')) return false;
        var lower = v.ToLowerInvariant();
        switch (kind)
        {
            case MatchKind.App:
                if (v.Length > 400) return false;
                if (!v.StartsWith('^')) return true;
                try { _ = new Regex(v); return true; } catch (ArgumentException) { return false; } // sing-box would refuse the whole config
            case MatchKind.Website:
                return lower.StartsWith("geosite:", StringComparison.Ordinal) || lower.StartsWith("geoip:", StringComparison.Ordinal) ? Database().IsMatch(lower) : Domain().IsMatch(lower);
            case MatchKind.Ip:
                if (lower.StartsWith("geoip:", StringComparison.Ordinal)) return Country().IsMatch(lower);
                var parts = v.Split('/');
                if (parts.Length > 2 || ParseIp(parts[0]) is not { } ip) return false;
                return parts.Length == 1 || (int.TryParse(parts[1], NumberStyles.None, CultureInfo.InvariantCulture, out var bits) && bits <= ip.GetAddressBytes().Length * 8);
            default:
                return int.TryParse(v, NumberStyles.None, CultureInfo.InvariantCulture, out var port) && port is >= 1 and <= 65535;
        }
    }

    /// <summary>IPAddress.Parse alone also takes "1", "0x7f.1" and "fe80::1%4".</summary>
    internal static IPAddress? ParseIp(string s) =>
        (s.Contains(':') ? !s.Contains('%') && !s.Contains('[') : s.Split('.') is { Length: 4 } p && p.All(x => x.Length is > 0 and < 4 && x.All(char.IsAsciiDigit) && (x.Length == 1 || x[0] != '0')))
        && IPAddress.TryParse(s, out var ip) ? ip : null;

    /// <summary>"https://www.Example.com/page" becomes "example.com".</summary>
    public static string? SiteName(string raw)
    {
        var s = raw.Trim().ToLowerInvariant();
        if (s.IndexOf("://", StringComparison.Ordinal) is >= 0 and var scheme) s = s[(scheme + 3)..];
        if (s.IndexOfAny(['/', '?', '#']) is >= 0 and var end) s = s[..end];
        s = s[(s.LastIndexOf('@') + 1)..];
        if (s.IndexOf(':') is >= 0 and var colon) s = s[..colon];
        if (s.StartsWith("www.", StringComparison.Ordinal)) s = s[4..];
        if (s.EndsWith('.')) s = s[..^1];
        // Names in other alphabets travel as punycode.
        if (s.Any(c => c > 127)) try { s = new IdnMapping().GetAscii(s); } catch (ArgumentException) { return null; }
        return !s.All(c => char.IsAsciiDigit(c) || c == '.') && !s.Contains('*') && IsValid(s, MatchKind.Website) ? s : null;
    }
}
