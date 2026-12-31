using System.Text.RegularExpressions;

namespace BubbleZip.Core;

/// <summary>
/// Removes secrets from everything an AI agent can receive. The agent API never serializes secret
/// fields at all, and every outgoing text also goes through here: known secret values of this PC and
/// anything that looks like a credential become placeholders, also in a log line or an error message.
/// </summary>
public sealed class Redactor
{
    readonly List<(string Secret, string Label)> values = [];

    public void Add(string? secret, string label)
    {
        if (secret?.Trim() is not { Length: >= 4 } s || values.Any(v => v.Secret == s)) return;
        values.Add((s, $"‹secret:{label}›"));
        values.Sort((a, b) => b.Secret.Length.CompareTo(a.Secret.Length)); // the longest first
    }

    /// <summary>Everything secret that this PC's data holds.</summary>
    public static Redactor Make(AppData data, ISecretStore secrets, params (string Label, string? Value)[] extra)
    {
        var r = new Redactor();
        string? Get(string key) { try { return secrets.Get(key); } catch (CoreException) { return null; } }
        foreach (var p in data.Proxies)
        {
            r.Add(Get(p.SecretKey), "password");
            r.Add(p.Username, "user");
            r.Add(p.Host, "proxy-address");
        }
        foreach (var s in data.Subscriptions)
        {
            if (Get(s.UrlSecretKey) is { } link)
            {
                r.Add(link, "subscription-link");
                if (Uri.TryCreate(link, UriKind.Absolute, out var url))
                {
                    if (s.Kind == SubscriptionKind.Subscription) r.Add(url.Host, "subscription-host");
                    foreach (var part in url.AbsolutePath.Split('/').Where(p => p.Length >= 8)) AddBoth(part);
                    foreach (var item in url.Query.TrimStart('?').Split('&'))
                        if (item.IndexOf('=') is >= 0 and var at) AddBoth(item[(at + 1)..]);
                }
            }
            if (Get(s.OutboundsSecretKey) is not { } text || JsonValue.TryParse(text) is not { } outbounds) continue;
            foreach (var o in (outbounds.Fields?.Values ?? []).Select(XrayBridge.Opened))
            {
                r.Add(o["server"]?.Str, "vpn-server");
                r.Add(o["uuid"]?.Str, "uuid");
                r.Add(o["password"]?.Str, "password");
                r.Add(o["obfs"]?["password"]?.Str, "password");
                r.Add(o["encryption"]?.Str, "key");
                foreach (var v in (o["transport"]?["masks"]?.Items ?? []).SelectMany(x => x["settings"]?.Fields?.Values ?? [])) r.Add(v.Str, "password");
                r.Add(o["tls"]?["reality"]?["public_key"]?.Str, "key");
                r.Add(o["tls"]?["reality"]?["short_id"]?.Str, "key");
            }
        }
        foreach (var (label, value) in extra) r.Add(value, label);
        return r;

        // As it stands in the link and as it reads.
        void AddBoth(string part) { r.Add(part, "token"); r.Add(Uri.UnescapeDataString(part), "token"); }
    }

    /// <summary>Credential-looking text, even when its value is not known.</summary>
    static readonly (Regex Pattern, string With)[] Patterns = new (string, string)[]
    {
        // scheme://user:password@host
        ("""([a-zA-Z][a-zA-Z0-9+.-]*://)[^\s/@"'<>]+@""", "$1‹secret:credentials›@"),
        // Whole VLESS / VMess / Trojan / SS links
        ("""\b(vless|vmess|trojan|ss|hysteria2?|hy2|tuic)://[^\s"'<>]+""", "$1://‹secret:link›"),
        // "password": "…" in JSON
        (""" ("(?:password|passwd|uuid|secret|token|private_key|public_key|short_id|psk)"\s*:\s*")[^"]*(") """.Trim(), "$1‹secret›$2"),
        ("""(?i)(authorization:\s*(?:bearer|basic)\s+)[A-Za-z0-9._~+/=-]+""", "$1‹secret:token›"),
        ("""\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b""", "‹secret:uuid›"),
        // Long opaque tokens in URLs (subscription paths and query values)
        ("""(https?://[^\s/"'<>]+/(?:[^\s"'<>?]*/)?)[A-Za-z0-9_-]{24,}""", "$1‹secret:token›"),
        ("""([?&](?:token|key|sub|secret|auth|password|uuid)=)[^\s&"'<>]+""", "$1‹secret:token›"),
    }.Select(p => (new Regex(p.Item1, RegexOptions.CultureInvariant), p.Item2)).ToArray();

    public string Redact(string text)
    {
        foreach (var (secret, label) in values) text = text.Replace(secret, label, StringComparison.Ordinal);
        foreach (var (pattern, with) in Patterns) text = pattern.Replace(text, with);
        return text;
    }

    public JsonValue Redact(JsonValue value) => value.Kind switch
    {
        JsonKind.String => Redact(value.Str!),
        JsonKind.Array => JsonValue.Arr(value.Items!.Select(Redact)),
        JsonKind.Object => JsonValue.Obj(value.Fields!.Select(f => KeyValuePair.Create(f.Key, Redact(f.Value)))),
        _ => value,
    };
}
