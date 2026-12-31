using System.Text.RegularExpressions;

namespace BubbleZip.Core;

/// <summary>Port of ServerCheck.swift. Asks the engines about the servers one by one: an engine takes a config whole or
/// not at all, and one server with a setting it does not know would keep protection from turning on.</summary>
public static partial class ServerCheck
{
    [GeneratedRegex(@"outbounds?\[(\d+)\]")]
    private static partial Regex Number();

    /// <summary>Ids of the servers an engine refuses, each with the reason. `singBox` and `xray` give null when the engine takes
    /// the config, otherwise what it said; they throw when it could not be asked: nothing is known about the servers then.</summary>
    public static Dictionary<string, string> Refused(IReadOnlyDictionary<string, JsonValue> outbounds, Func<JsonValue, string?> singBox, Func<JsonValue, string?> xray)
    {
        var all = outbounds.OrderBy(o => o.Key, StringComparer.Ordinal).Select(o => (Tag: o.Key, Spec: XrayBridge.Opened(o.Value))).ToList();
        var found = new Dictionary<string, string>();
        Sift(all.Where(s => !XrayBridge.Carries(s.Spec)).ToList(), found, true,
            part => singBox(JsonValue.Obj(("outbounds", JsonValue.Arr(part.Select(s => s.Spec.With("tag", s.Tag)))))));
        Sift(all.Where(s => XrayBridge.Carries(s.Spec)).ToList(), found, false, part => xray(XrayBridge.Config(part, XrayBridge.Ports.Test)));
        return found;
    }

    /// <summary>Takes the refused ones out: by the number in the answer, or by halves when there is none.</summary>
    static void Sift(List<(string Tag, JsonValue Spec)> left, Dictionary<string, string> found, bool numbered, Func<List<(string Tag, JsonValue Spec)>, string?> ask)
    {
        while (left.Count > 0 && ask(left) is { } answer)
        {
            if (numbered && Number().Match(answer) is { Success: true } m && int.TryParse(m.Groups[1].Value, out var i) && i < left.Count)
            {
                found[left[i].Tag] = Reason(answer);
                left.RemoveAt(i);
            }
            else if (left.Count == 1)
            {
                found[left[0].Tag] = Reason(answer);
                return;
            }
            else
            {
                Sift(left[..(left.Count / 2)], found, numbered, ask);
                Sift(left[(left.Count / 2)..], found, numbered, ask);
                return;
            }
        }
    }

    /// <summary>The end of the engine's answer says what is wrong. It must not show a key.</summary>
    static string Reason(string answer)
    {
        var last = answer.Split('\n', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries).LastOrDefault() ?? answer;
        var end = new Redactor().Redact(string.Join(": ", last.Split(": ")[^Math.Min(2, last.Split(": ").Length)..]));
        return LF($"The settings of this server do not fit: {(end.Length > 120 ? end[..120] : end)}");
    }
}
