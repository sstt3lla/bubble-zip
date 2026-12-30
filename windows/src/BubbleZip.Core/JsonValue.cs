using System.Diagnostics.CodeAnalysis;
using System.Text;
using System.Text.Json;

namespace BubbleZip.Core;

public enum JsonKind { Null, Bool, Number, String, Array, Object }

/// <summary>A loosely typed JSON value. sing-box configs and the kit's JSON files are open-ended,
/// so they are built and compared as values. The order of keys does not matter for equality.</summary>
public sealed class JsonValue : IEquatable<JsonValue>
{
    public static readonly JsonValue Null = new(JsonKind.Null, null);
    public JsonKind Kind { get; }
    private readonly object? raw;

    private JsonValue(JsonKind kind, object? raw) { Kind = kind; this.raw = raw; }

    /// <summary>No string is "no value", so Obj and With leave the key out; an explicit null is JsonValue.Null.</summary>
    [return: NotNullIfNotNull(nameof(s))]
    public static implicit operator JsonValue?(string? s) => s is null ? null : new(JsonKind.String, s);
    public static implicit operator JsonValue(bool b) => new(JsonKind.Bool, b);
    public static implicit operator JsonValue(int n) => new(JsonKind.Number, (double)n);
    public static implicit operator JsonValue(long n) => new(JsonKind.Number, (double)n);
    public static implicit operator JsonValue(double n) => new(JsonKind.Number, n);
    public static implicit operator JsonValue(JsonValue[] a) => Arr(a);
    public static implicit operator JsonValue(List<JsonValue> a) => Arr(a);
    public static implicit operator JsonValue(string[] a) => Strings(a);

    public static JsonValue Arr(params IEnumerable<JsonValue> items) => new(JsonKind.Array, items.ToArray());
    public static JsonValue Strings(IEnumerable<string> items) => Arr(items.Select(s => (JsonValue)s));

    /// <summary>An object; a pair with a null value is left out.</summary>
    public static JsonValue Obj(params (string Key, JsonValue? Value)[] pairs)
    {
        var d = new Dictionary<string, JsonValue>();
        foreach (var (k, v) in pairs) if (v is not null) d[k] = v;
        return new(JsonKind.Object, d);
    }
    public static JsonValue Obj(IEnumerable<KeyValuePair<string, JsonValue>> pairs) =>
        new(JsonKind.Object, new Dictionary<string, JsonValue>(pairs));

    private static readonly Dictionary<string, JsonValue> Empty = [];
    public string? Str => raw as string;
    public bool? Bool => raw is bool b ? b : null;
    public double? Num => raw is double d ? d : null;
    public int? Int => raw is double d && Math.Abs(d) < int.MaxValue ? (int)d : null;
    public IReadOnlyList<JsonValue>? Items => raw as JsonValue[];
    public IReadOnlyDictionary<string, JsonValue>? Fields => raw as Dictionary<string, JsonValue>;
    public JsonValue? this[string key] => (raw as Dictionary<string, JsonValue> ?? Empty).GetValueOrDefault(key);
    /// <summary>A string or a number as text: panels write ports and flags either way.</summary>
    public string? Text => raw switch
    {
        string s => s,
        double n => n.ToString(System.Globalization.CultureInfo.InvariantCulture),
        bool b => b ? "true" : "false",
        _ => null,
    };
    public List<string> StringItems => Items?.Select(i => i.Str).OfType<string>().ToList() ?? [];

    /// <summary>A copy with one key changed, or removed when the value is null.</summary>
    public JsonValue With(string key, JsonValue? value)
    {
        if (Kind != JsonKind.Object) return this;
        var d = new Dictionary<string, JsonValue>((Dictionary<string, JsonValue>)raw!);
        if (value is null) d.Remove(key); else d[key] = value;
        return new(JsonKind.Object, d);
    }

    /// <summary>Python-style truthiness, used where the kit's scripts write `if val:`.</summary>
    public bool IsTruthy => raw switch
    {
        bool b => b,
        double n => n != 0,
        string s => s.Length > 0,
        JsonValue[] a => a.Length > 0,
        Dictionary<string, JsonValue> o => o.Count > 0,
        _ => false
    };

    public bool Equals(JsonValue? o)
    {
        if (o is null || o.Kind != Kind) return false;
        if (ReferenceEquals(this, o)) return true;
        switch (raw)
        {
            case null: return true;
            case JsonValue[] a: return a.SequenceEqual((JsonValue[])o.raw!);
            case Dictionary<string, JsonValue> d:
                var e = (Dictionary<string, JsonValue>)o.raw!;
                return d.Count == e.Count && d.All(p => e.TryGetValue(p.Key, out var v) && v.Equals(p.Value));
            default: return raw.Equals(o.raw);
        }
    }
    public override bool Equals(object? obj) => Equals(obj as JsonValue);
    public override int GetHashCode() => raw switch
    {
        null => 0,
        JsonValue[] a => a.Aggregate(17, (h, v) => h * 31 + v.GetHashCode()),
        Dictionary<string, JsonValue> d => d.Aggregate(19, (h, p) => h ^ HashCode.Combine(p.Key, p.Value.GetHashCode())),
        _ => raw.GetHashCode()
    };
    public static bool operator ==(JsonValue? a, JsonValue? b) => a is null ? b is null : a.Equals(b);
    public static bool operator !=(JsonValue? a, JsonValue? b) => !(a == b);

    public static JsonValue Parse(string text) { using var d = JsonDocument.Parse(text); return From(d.RootElement); }
    public static JsonValue Parse(ReadOnlyMemory<byte> utf8) { using var d = JsonDocument.Parse(utf8); return From(d.RootElement); }
    public static JsonValue? TryParse(string text)
    {
        try { return Parse(text); } catch (JsonException) { return null; }
    }

    public static JsonValue From(JsonElement e) => e.ValueKind switch
    {
        JsonValueKind.String => e.GetString()!,
        JsonValueKind.Number => e.GetDouble(),
        JsonValueKind.True => true,
        JsonValueKind.False => false,
        JsonValueKind.Array => Arr(e.EnumerateArray().Select(From).ToArray()),
        JsonValueKind.Object => FromObject(e),
        _ => Null
    };
    private static JsonValue FromObject(JsonElement e)
    {
        var d = new Dictionary<string, JsonValue>();
        foreach (var p in e.EnumerateObject()) d[p.Name] = From(p.Value);
        return new(JsonKind.Object, d);
    }

    /// <summary>Sorted keys, so the same value is always the same text.</summary>
    public byte[] Encode(bool pretty = true)
    {
        using var m = new MemoryStream();
        using (var w = new Utf8JsonWriter(m, new JsonWriterOptions
        {
            Indented = pretty,
            Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping
        })) Write(w);
        return m.ToArray();
    }
    public string ToJson(bool pretty = false) => Encoding.UTF8.GetString(Encode(pretty));
    public override string ToString() => ToJson();

    private void Write(Utf8JsonWriter w)
    {
        switch (raw)
        {
            case null: w.WriteNullValue(); break;
            case bool b: w.WriteBooleanValue(b); break;
            case double n when Math.Round(n) == n && Math.Abs(n) < 1e15: w.WriteNumberValue((long)n); break;
            case double n: w.WriteNumberValue(n); break;
            case string s: w.WriteStringValue(s); break;
            case JsonValue[] a:
                w.WriteStartArray();
                foreach (var v in a) v.Write(w);
                w.WriteEndArray();
                break;
            case Dictionary<string, JsonValue> o:
                w.WriteStartObject();
                foreach (var k in o.Keys.Order(StringComparer.Ordinal)) { w.WritePropertyName(k); o[k].Write(w); }
                w.WriteEndObject();
                break;
        }
    }
}
