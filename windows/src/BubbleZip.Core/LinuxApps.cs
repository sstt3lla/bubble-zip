using System.Diagnostics;
using System.Text.RegularExpressions;

namespace BubbleZip.Core;

/// <summary>The programs of a Linux desktop a person could want to route: entries of the app menu (deb, Snap, Flatpak,
/// AppImage) with the program each of them really runs. Only names and icons are read.</summary>
public static partial class LinuxApps
{
    public sealed record Found(AppTarget App, string? IconFile);

    static IEnumerable<string> MenuFolders(string home) =>
    [
        Path.Combine(home, ".local/share/applications"), "/usr/local/share/applications", "/usr/share/applications", "/var/lib/snapd/desktop/applications",
        Path.Combine(home, ".local/share/flatpak/exports/share/applications"), "/var/lib/flatpak/exports/share/applications",
    ];

    public static List<Found> Scan(string home, string language)
    {
        var all = new Dictionary<string, Found>();
        var seen = new HashSet<string>();
        foreach (var folder in MenuFolders(home).Where(Directory.Exists))
            foreach (var file in Directory.EnumerateFiles(folder, "*.desktop", new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true }))
            {
                if (!seen.Add(Path.GetFileName(file))) continue; // the person's own entry wins over the common one
                string[] lines;
                try { lines = File.ReadAllLines(file); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { continue; }
                if (Entry(lines, language) is not { } entry || Program(entry.Exec) is not { } program || program.StartsWith(AppContext.BaseDirectory, StringComparison.Ordinal)) continue;
                all.TryAdd(program, new(new AppTarget(program, entry.Name), IconFile(entry.Icon, home)));
            }
        var running = RunningPrograms();
        return [.. all.Values.Select(f => f with { App = f.App with { Running = IsRunning(f.App, running) } })
            .OrderByDescending(f => f.App.Running).ThenBy(f => f.App.Name, StringComparer.CurrentCultureIgnoreCase)];
    }

    /// <summary>The app's name, command and icon; null for an entry the menu does not show.</summary>
    internal static (string Name, string Exec, string? Icon)? Entry(IReadOnlyList<string> lines, string language)
    {
        var values = new Dictionary<string, string>();
        var inside = false;
        foreach (var line in lines)
        {
            if (line.StartsWith('[')) { inside = line.Trim() == "[Desktop Entry]"; continue; }
            if (inside && line.IndexOf('=') is > 0 and var at) values.TryAdd(line[..at].Trim(), line[(at + 1)..].Trim());
        }
        if (values.GetValueOrDefault("Type", "Application") != "Application" || values.GetValueOrDefault("NoDisplay") == "true" || values.GetValueOrDefault("Hidden") == "true"
            || values.GetValueOrDefault("Terminal") == "true" || !values.TryGetValue("Exec", out var exec)) return null;
        var name = values.GetValueOrDefault($"Name[{language}]") ?? values.GetValueOrDefault("Name");
        return string.IsNullOrEmpty(name) ? null : (name, exec, values.GetValueOrDefault("Icon"));
    }

    /// <summary>The words of a command line; quotes as the specification of desktop entries has them.</summary>
    internal static List<string> Words(string exec) => [.. Word().Matches(exec).Select(m => m.Groups[1].Success ? Regex.Replace(m.Groups[1].Value, @"\\(.)", "$1") : m.Value)];
    [GeneratedRegex("\"((?:[^\"\\\\]|\\\\.)*)\"|[^\\s\"]+")] private static partial Regex Word();

    /// <summary>The program behind a command, as the kernel will name it; null when a rule could not tell it from others.</summary>
    internal static string? Program(string exec)
    {
        var words = Words(exec);
        var first = words.FindIndex(w => w != "env" && !(w.Contains('=') && !w.StartsWith('/')));
        if (first < 0) return null;
        var command = words[first];
        if (Path.GetFileName(command) == "flatpak")
            return words.FirstOrDefault(w => w.StartsWith("--command=", StringComparison.Ordinal)) is { } inner ? "/app/bin/" + Path.GetFileName(inner[10..]) : null;
        if (command.StartsWith("/snap/bin/", StringComparison.Ordinal)) return Snap(command[10..]);
        if (!command.StartsWith('/'))
        {
            var found = (Environment.GetEnvironmentVariable("PATH") ?? "/usr/local/bin:/usr/bin:/bin:/usr/games").Split(':').Select(d => Path.Combine(d, command)).FirstOrDefault(File.Exists);
            if (found is null) return null;
            command = found;
            if (command.StartsWith("/snap/bin/", StringComparison.Ordinal)) return Snap(command[10..]);
        }
        return Real(command);
    }

    static string Snap(string name) => $"/snap/{name.Split('.')[0]}/current/{name.Split('.')[^1]}";

    static readonly string[] Interpreters = ["python", "perl", "bash", "dash", "sh", "ruby", "gjs", "java", "node", "env", "pkexec", "sudo", "snap", "wine", "xdg-open", "electron"];
    static bool IsInterpreter(string path) => Interpreters.Contains(Path.GetFileName(path).TrimEnd('0', '1', '2', '3', '4', '5', '6', '7', '8', '9', '.', '-'));

    /// <summary>Follows links, and a small script to the program it starts: /usr/bin/thunderbird runs /usr/lib/thunderbird/thunderbird.</summary>
    static string? Real(string path, int depth = 0)
    {
        try
        {
            path = Resolve(path);
            if (path.EndsWith(".AppImage", StringComparison.OrdinalIgnoreCase)) return path;
            if (IsProgram(path)) return IsInterpreter(path) ? null : path;
            // A script in a folder of its own (/opt/google/chrome/google-chrome): the rule takes the folder.
            if (new AppTarget(path, "").RuleValues is [['^', ..]]) return path;
            if (depth > 2 || new FileInfo(path).Length > 64 * 1024) return null;
            foreach (Match m in Absolute().Matches(File.ReadAllText(path)))
            {
                if (m.Value.StartsWith("/snap/bin/", StringComparison.Ordinal)) return Snap(m.Value[10..]);
                if (File.Exists(m.Value) && !IsInterpreter(m.Value) && Resolve(m.Value) != path && Real(m.Value, depth + 1) is { } real) return real;
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        return null;
    }
    [GeneratedRegex(@"(?<![\w$}./-])/(?:usr|opt|snap)/[\w./+-]+")] private static partial Regex Absolute();

    /// <summary>The file itself: no link is left in any part of its path (/bin is a link to /usr/bin).</summary>
    static string Resolve(string path)
    {
        for (var turns = 0; turns < 40; turns++)
        {
            var parts = path.Split('/', StringSplitOptions.RemoveEmptyEntries);
            var at = "";
            var changed = false;
            for (var i = 0; i < parts.Length; i++)
            {
                at += "/" + parts[i];
                if (new FileInfo(at).LinkTarget is not { } target) continue;
                path = Path.GetFullPath(Path.Combine([Path.GetDirectoryName(at)!, target, .. parts[(i + 1)..]]));
                changed = true;
                break;
            }
            if (!changed) return "/" + string.Join('/', parts);
        }
        throw new IOException("links in a circle");
    }

    static bool IsProgram(string path)
    {
        using var f = File.OpenRead(path);
        Span<byte> head = stackalloc byte[4];
        return f.Read(head) == 4 && head.SequenceEqual("\u007fELF"u8);
    }

    // MARK: what is open now

    static List<string> RunningPrograms() => [.. Process.GetProcesses().Select(p =>
    {
        using (p)
            try { return new FileInfo($"/proc/{p.Id}/exe").LinkTarget; } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }).OfType<string>().Distinct()];

    static bool IsRunning(AppTarget app, List<string> running) =>
        app.RuleValues.Select(v => new Regex(KitExporter.ProgramPattern(v))).Any(r => running.Any(p => r.IsMatch(p)));

    // MARK: icons

    /// <summary>A PNG of the icon near 48 points; null when the theme has only drawings (SVG).</summary>
    internal static string? IconFile(string? icon, string home)
    {
        if (string.IsNullOrEmpty(icon)) return null;
        if (icon.StartsWith('/')) return icon.EndsWith(".png", StringComparison.OrdinalIgnoreCase) && File.Exists(icon) ? icon : null;
        if (icon.Contains('/')) return null;
        var name = icon.EndsWith(".png", StringComparison.Ordinal) ? icon : icon + ".png";
        var roots = new[] { Path.Combine(home, ".local/share"), "/usr/local/share", "/usr/share", Path.Combine(home, ".local/share/flatpak/exports/share"), "/var/lib/flatpak/exports/share" };
        foreach (var size in new[] { "48x48", "64x64", "128x128", "256x256", "32x32", "512x512" })
            foreach (var root in roots)
                foreach (var theme in new[] { "hicolor", "Yaru", "Humanity", "Adwaita" })
                    if (Path.Combine(root, "icons", theme, size, "apps", name) is var file && File.Exists(file)) return file;
        return roots.Select(r => Path.Combine(r, "pixmaps", name)).FirstOrDefault(File.Exists);
    }

    /// <summary>A program picked by hand.</summary>
    public static AppTarget Target(string path)
    {
        try { path = Resolve(path); } catch (IOException) { }
        return new(path, Path.GetFileNameWithoutExtension(path));
    }
}
