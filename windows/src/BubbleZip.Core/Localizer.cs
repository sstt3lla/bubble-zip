using System.Globalization;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;

namespace BubbleZip.Core;

public enum AppLanguage { Ru, En }

/// <summary>The language of the app. English texts are the keys; the Russian ones come from the Mac
/// dictionary plus `ru.windows.strings`. Changing it needs no restart.</summary>
public static partial class Localizer
{
    private static readonly Lazy<Dictionary<string, string>> Russian = new(() =>
    {
        var all = new Dictionary<string, string>();
        foreach (var name in new[] { "ru.strings", "ru.windows.strings" })
            foreach (var (k, v) in Load(name)) all[k] = v;
        return all;
    });

    /// <summary>Texts about Windows that read differently on Linux, by the same keys.</summary>
    private static readonly Lazy<Dictionary<string, string>> LinuxEnglish = new(() => Load("linux.strings").ToDictionary(x => x.Item1, x => x.Item2));
    private static readonly Lazy<Dictionary<string, string>> LinuxRussian = new(() => Load("ru.linux.strings").ToDictionary(x => x.Item1, x => x.Item2));
    public static IReadOnlyDictionary<string, string> LinuxTexts(AppLanguage l) => l == AppLanguage.Ru ? LinuxRussian.Value : LinuxEnglish.Value;
    private static readonly bool OnLinux = OperatingSystem.IsLinux();

    /// <summary>The language the user chose; null follows the system.</summary>
    public static AppLanguage? Choice { get; set; }
    public static AppLanguage Language => Choice ?? WindowsLanguage();
    public static string Title(this AppLanguage l) => l == AppLanguage.Ru ? "Русский" : "English";

    // Asked from Windows itself: the app runs in the invariant culture.
    private static AppLanguage WindowsLanguage() =>
        OnLinux ? LinuxLanguage() : OperatingSystem.IsWindows() && (GetUserDefaultUILanguage() & 0x3ff) == 0x19 ? AppLanguage.Ru : AppLanguage.En;

    /// <summary>As gettext does it: the first of these that says anything.</summary>
    private static AppLanguage LinuxLanguage() => new[] { "LANGUAGE", "LC_ALL", "LC_MESSAGES", "LANG" }.Select(Environment.GetEnvironmentVariable)
        .FirstOrDefault(v => !string.IsNullOrEmpty(v))?.StartsWith("ru", StringComparison.OrdinalIgnoreCase) == true ? AppLanguage.Ru : AppLanguage.En;

    [DllImport("kernel32.dll")]
    private static extern ushort GetUserDefaultUILanguage();

    /// <summary>The text in the app's language.</summary>
    public static string L(string key) => OnLinux && LinuxTexts(Language).TryGetValue(key, out var own) ? own : Language == AppLanguage.Ru ? Russian.Value.GetValueOrDefault(key, key) : key;

    /// <summary>The same with inserted values: every `{…}` is `%@` in the key.</summary>
    public static string LF(FormattableString text) => Fill(L(Pattern(text)),
        text.GetArguments().Select(a => Convert.ToString(a, CultureInfo.InvariantCulture) ?? "").ToArray());

    public static string Pattern(FormattableString text) =>
        Placeholder().Replace(text.Format, "%@").Replace("{{", "{").Replace("}}", "}");

    /// <summary>Puts the values into a template: `%@` in order, `%1$@` by number. Nothing else is
    /// special, so a percent sign in a text is safe.</summary>
    public static string Fill(string template, params string[] values)
    {
        if (values.Length == 0) return template;
        var o = new StringBuilder();
        for (int i = 0, next = 0; i < template.Length;)
        {
            var tail = template.AsSpan(i);
            if (tail.StartsWith("%@"))
            {
                if (next < values.Length) o.Append(values[next]);
                next++;
                i += 2;
            }
            else if (tail.Length >= 4 && tail[0] == '%' && tail[1] >= '1' && tail[1] - '0' <= values.Length && tail[2..].StartsWith("$@"))
            {
                o.Append(values[tail[1] - '1']);
                i += 4;
            }
            else o.Append(template[i++]);
        }
        return o.ToString();
    }

    public static IReadOnlyDictionary<string, string> RussianTexts => Russian.Value;

    private static IEnumerable<(string, string)> Load(string resource)
    {
        using var s = typeof(Localizer).Assembly.GetManifestResourceStream(resource)!;
        var text = new StreamReader(s, Encoding.UTF8).ReadToEnd();
        foreach (Match m in Entry().Matches(text)) yield return (Unescape(m.Groups[1].Value), Unescape(m.Groups[2].Value));
    }
    private static string Unescape(string s) =>
        Escape().Replace(s, m => m.Groups[1].Value switch { "n" => "\n", "t" => "\t", var c => c });

    [GeneratedRegex(@"^\s*""((?:[^""\\]|\\.)*)""\s*=\s*""((?:[^""\\]|\\.)*)""\s*;", RegexOptions.Multiline | RegexOptions.Singleline)]
    private static partial Regex Entry();
    [GeneratedRegex(@"\\(.)", RegexOptions.Singleline)] private static partial Regex Escape();
    [GeneratedRegex(@"(?<!\{)\{\d+[^{}]*\}")] private static partial Regex Placeholder();
}
