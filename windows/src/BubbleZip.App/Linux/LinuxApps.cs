using System.Diagnostics;
using Avalonia.Media.Imaging;
using BubbleZip.Core;

namespace BubbleZip.App;

/// <summary>Finds the programs a person could want to route by the `.desktop` files of the menu. Only names and icons are read.</summary>
static class LinuxApps
{
    static string Home => Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);

    static IEnumerable<string> Shares => new[] { Path.Combine(Home, ".local/share"), Path.Combine(Home, ".local/share/flatpak/exports/share"),
        "/usr/local/share", "/usr/share", "/var/lib/flatpak/exports/share", "/var/lib/snapd/desktop" };

    public static readonly Dictionary<string, string> Icons = [];

    public static List<AppTarget> Find()
    {
        var running = Running();
        var all = new Dictionary<string, AppTarget>();
        foreach (var file in Shares.Select(s => Path.Combine(s, "applications")).Where(Directory.Exists)
            .SelectMany(d => Directory.EnumerateFiles(d, "*.desktop", new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true })))
        {
            string text;
            try { text = File.ReadAllText(file); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { continue; }
            if (DesktopFile.Parse(text, Localizer.Language == AppLanguage.Ru ? "ru" : null) is not { Hidden: false, NoDisplay: false, Name: { } name } d) continue;
            if (Resolve(DesktopFile.Program(d.Exec), text) is not { } path || path.StartsWith(AppContext.BaseDirectory, StringComparison.Ordinal)) continue;
            var target = new AppTarget(path, name);
            if (!all.TryAdd(path, target with { Running = target.RuleValues.Any(v => running.Any(r => v.StartsWith('^') ? r.StartsWith(AppTarget.Unescape(v[1..]), StringComparison.Ordinal) : r == v)) })) continue;
            if (d.Icon is { } icon && Picture(icon) is { } picture) lock (Icons) Icons[path] = picture;
        }
        return [.. all.Values.OrderByDescending(a => a.Running).ThenBy(a => a.Name, StringComparer.CurrentCultureIgnoreCase)];
    }

    static HashSet<string> Running()
    {
        var all = new HashSet<string>();
        foreach (var dir in Directory.EnumerateDirectories("/proc").Where(d => char.IsAsciiDigit(Path.GetFileName(d)[0])))
            try { if (new FileInfo($"{dir}/exe").LinkTarget is { } exe) all.Add(exe); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { } // somebody else's program
        return all;
    }

    /// <summary>The file the kernel will name as the program: links are followed, and a start script next to its program gives the folder.</summary>
    static string? Resolve(string? program, string desktop)
    {
        if (program is null) return null;
        // Snap starts everything through one program of its own; the apps lie in /snap/name.
        if (program.StartsWith("/snap/bin/", StringComparison.Ordinal))
        {
            var name = Path.GetFileName(program).Split('.')[0];
            return Directory.Exists($"/snap/{name}/current") ? $"/snap/{name}/current/{name}" : null;
        }
        if (Path.GetFileName(program) is "flatpak" or "snap" or "sh" or "bash" or "pkexec" or "gapplication" or "xdg-open") return null;
        var path = program.StartsWith('/') ? program : (Environment.GetEnvironmentVariable("PATH") ?? "/usr/bin").Split(':').Select(d => Path.Combine(d, program)).FirstOrDefault(File.Exists);
        for (var i = 0; i < 10 && path is not null && File.Exists(path); i++)
        {
            if (new FileInfo(path).LinkTarget is not { } next) return path;
            path = Path.GetFullPath(next, Path.GetDirectoryName(path)!);
        }
        return null;
    }

    /// <summary>A PNG of the icon, the smallest that is not blurred. Themes also have SVG, which the app does not draw here.</summary>
    static string? Picture(string icon)
    {
        if (icon.StartsWith('/')) return icon.EndsWith(".png", StringComparison.OrdinalIgnoreCase) && File.Exists(icon) ? icon : null;
        foreach (var share in Shares)
        {
            foreach (var size in new[] { "48x48", "64x64", "128x128", "256x256", "512x512", "32x32" })
                if (Path.Combine(share, "icons/hicolor", size, "apps", icon + ".png") is var file && File.Exists(file)) return file;
            if (Path.Combine(share, "pixmaps", icon + ".png") is var old && File.Exists(old)) return old;
        }
        return null;
    }

    public static Bitmap? Icon(string path)
    {
        string? file;
        lock (Icons) file = Icons.GetValueOrDefault(path);
        if (file is null) return null;
        try { using var s = File.OpenRead(file); return Bitmap.DecodeToWidth(s, 44); }
        catch (Exception) { return null; } // a broken picture of another program must not break the list
    }
}
