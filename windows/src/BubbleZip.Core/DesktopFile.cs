namespace BubbleZip.Core;

/// <summary>A `.desktop` file of Linux: how a program is called, started and shown.</summary>
public sealed record DesktopFile(string? Name, string? Exec, string? Icon, bool Hidden, bool NoDisplay, bool AutostartEnabled)
{
    /// <summary>Only the main section counts; the others are actions of the right button. Of two equal keys the first is taken.</summary>
    public static DesktopFile? Parse(string text, string? language = null)
    {
        var all = new Dictionary<string, string>();
        var inside = false;
        foreach (var raw in text.Split('\n'))
        {
            var line = raw.Trim();
            if (line.StartsWith('[')) { inside = line == "[Desktop Entry]"; continue; }
            if (!inside || line.StartsWith('#') || line.IndexOf('=') is not (> 0 and var at)) continue;
            all.TryAdd(line[..at].Trim(), line[(at + 1)..].Trim());
        }
        if (all.Count == 0) return null;
        bool Is(string key) => all.GetValueOrDefault(key) == "true";
        var name = language is not null && all.TryGetValue($"Name[{language}]", out var own) ? own : all.GetValueOrDefault("Name");
        return new(name, all.GetValueOrDefault("Exec"), all.GetValueOrDefault("Icon"), Is("Hidden"), Is("NoDisplay"), all.GetValueOrDefault("X-GNOME-Autostart-enabled") != "false");
    }

    /// <summary>The program of an Exec line, without `env A=B` in front and without arguments: `env X=1 "/opt/a b/c" %U` gives `/opt/a b/c`.</summary>
    public static string? Program(string? exec)
    {
        var words = new List<string>();
        var word = new System.Text.StringBuilder();
        var (quoted, any) = (false, false);
        foreach (var c in (exec ?? "") + " ")
        {
            if (c == '"') { quoted = !quoted; any = true; }
            else if (c == ' ' && !quoted) { if (any) words.Add(word.ToString()); word.Clear(); any = false; }
            else { word.Append(c); any = true; }
        }
        var rest = words.SkipWhile((w, i) => (i == 0 && Path.GetFileName(w) == "env") || (i > 0 && Path.GetFileName(words[0]) == "env" && w.Contains('=')));
        return rest.FirstOrDefault();
    }
}
