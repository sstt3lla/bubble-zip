using System.Collections.Concurrent;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using Avalonia;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using BubbleZip.Core;
using Microsoft.Win32;

namespace BubbleZip.App;

/// <summary>Finds the programs a person could want to route: the Start menu, the registered programs, and what is open now
/// (apps of the Microsoft Store have no file of their own in the Start menu). Only names and icons are read.</summary>
public static class InstalledApps
{
    const int Side = 32;
    static readonly ConcurrentDictionary<string, byte[]?> Pixels = new(StringComparer.OrdinalIgnoreCase);
    static readonly Dictionary<string, Bitmap?> Pictures = new(StringComparer.OrdinalIgnoreCase);

    public static AppTarget Target(string path) => OperatingSystem.IsLinux() ? LinuxApps.Target(path) : new(path, Name(path));

    static string Name(string path)
    {
        try { if (FileVersionInfo.GetVersionInfo(path).FileDescription?.Trim() is { Length: > 1 and < 60 } d) return d; } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        return Path.GetFileNameWithoutExtension(path);
    }

    static readonly ConcurrentDictionary<string, string> LinuxIcons = new();

    static List<AppTarget> ScanLinux()
    {
        var found = LinuxApps.Scan(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), Localizer.Language == AppLanguage.Ru ? "ru" : "en");
        foreach (var f in found) if (f.IconFile is { } file) LinuxIcons[f.App.Path] = file;
        return [.. found.Select(f => f.App)];
    }

    static Bitmap? LinuxIcon(string path)
    {
        if (!LinuxIcons.TryGetValue(path, out var file)) return null;
        try { using var s = File.OpenRead(file); return Bitmap.DecodeToWidth(s, Side * 2); }
        catch (Exception) { return null; } // a broken picture of another program must not break the list
    }

    public static IReadOnlyList<AppTarget> Scan(bool sandbox)
    {
        if (OperatingSystem.IsLinux())
            return !sandbox ? ScanLinux() : [.. new[] { ("Discord", "/usr/share/discord/Discord"), ("Google Chrome", "/opt/google/chrome/chrome"), ("Firefox", "/snap/firefox/current/firefox"),
                ("Steam", "/usr/bin/steam"), ("Telegram Desktop", "/snap/telegram-desktop/current/telegram-desktop"), ("Visual Studio Code", "/usr/share/code/code") }.Select((a, i) => new AppTarget(a.Item2, a.Item1) { Running = i is 1 or 4 })];
        if (sandbox || !OperatingSystem.IsWindows())
            return [.. new[] { ("Discord", @"C:\Users\alex\AppData\Local\Discord\app-1.0.9\Discord.exe"), ("Google Chrome", @"C:\Program Files\Google\Chrome\Application\chrome.exe"),
                ("Microsoft Edge", @"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"), ("Mozilla Firefox", @"C:\Program Files\Mozilla Firefox\firefox.exe"),
                ("Steam", @"C:\Program Files (x86)\Steam\steam.exe"), ("Telegram Desktop", @"C:\Users\alex\AppData\Roaming\Telegram Desktop\Telegram.exe") }.Select((a, i) => new AppTarget(a.Item2, a.Item1) { Running = i is 1 or 5 })];
        List<AppTarget> found = [];
        // The shell wants a thread of its own kind.
        var t = new Thread(() => { if (OperatingSystem.IsWindows()) found = Find(); });
        t.SetApartmentState(ApartmentState.STA);
        t.Start();
        t.Join();
        return found;
    }

    [SupportedOSPlatform("windows")]
    static List<AppTarget> Find()
    {
        var all = new Dictionary<string, AppTarget>(StringComparer.OrdinalIgnoreCase);
        var windows = Environment.GetFolderPath(Environment.SpecialFolder.Windows) + "\\";
        void Add(string? path, string? name, bool running = false)
        {
            path = Environment.ExpandEnvironmentVariables(path ?? "").Trim('"', ' ');
            if (!path.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) || path.StartsWith(windows, StringComparison.OrdinalIgnoreCase)) return;
            if (all.TryGetValue(path, out var existing))
            {
                if (running) all[path] = existing with { Running = true };
                return;
            }
            // Uninstallers and helpers are not what one routes.
            if (new[] { "unins", "uninstall", "setup", "crash", "update" }.Any(w => Path.GetFileName(path).StartsWith(w, StringComparison.OrdinalIgnoreCase)) || !File.Exists(path)) return;
            if (Path.GetDirectoryName(path)?.Equals(AppContext.BaseDirectory.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase) == true) return;
            all[path] = new(path, name ?? Name(path)) { Running = running };
            Pixels.GetOrAdd(path, Read);
        }
        foreach (var folder in new[] { Environment.SpecialFolder.CommonPrograms, Environment.SpecialFolder.Programs })
        {
            var options = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true };
            if (Directory.Exists(Environment.GetFolderPath(folder)))
                foreach (var link in Directory.EnumerateFiles(Environment.GetFolderPath(folder), "*.lnk", options)) Add(TargetOf(link), Path.GetFileNameWithoutExtension(link));
        }
        foreach (var root in new[] { Registry.LocalMachine, Registry.CurrentUser })
        {
            using var paths = root.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths");
            foreach (var name in paths?.GetSubKeyNames() ?? []) { using var k = paths!.OpenSubKey(name); Add(k?.GetValue(null) as string, null); }
        }
        foreach (var p in Process.GetProcesses())
            using (p)
                try { if (p.MainWindowHandle != 0) Add(p.MainModule?.FileName, null, running: true); } catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { }
        return [.. all.Values.OrderByDescending(a => a.Running).ThenBy(a => a.Name, StringComparer.CurrentCultureIgnoreCase)];
    }

    // MARK: shortcuts

    [ComImport, Guid("00021401-0000-0000-C000-000000000046")] class ShellLink;
    [ComImport, Guid("000214F9-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IShellLink { void GetPath([Out, MarshalAs(UnmanagedType.LPArray, SizeParamIndex = 1)] char[] path, int size, nint data, uint flags); }
    [ComImport, Guid("0000010B-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPersistFile { void GetClassID(out Guid id); [PreserveSig] int IsDirty(); void Load([MarshalAs(UnmanagedType.LPWStr)] string file, uint mode); }

    [SupportedOSPlatform("windows")]
    static string? TargetOf(string link)
    {
        object? shell = null;
        try
        {
            shell = new ShellLink();
            ((IPersistFile)shell).Load(link, 0);
            var path = new char[1024];
            ((IShellLink)shell).GetPath(path, path.Length, 0, 4);
            return new string(path, 0, Math.Max(Array.IndexOf(path, '\0'), 0));
        }
        catch (Exception e) when (e is COMException or IOException or UnauthorizedAccessException or InvalidCastException) { return null; }
        finally { if (shell is not null) Marshal.ReleaseComObject(shell); }
    }

    // MARK: icons

    [SupportedOSPlatform("windows")]
    static byte[]? Read(string path)
    {
        var info = new Win32.FileInfo();
        if (Win32.SHGetFileInfo(path, 0, ref info, Marshal.SizeOf<Win32.FileInfo>(), 0x100) == 0 || info.Icon == 0) return null;
        var screen = Win32.GetDC(0);
        var dc = Win32.CreateCompatibleDC(screen);
        var header = new Win32.BitmapHeader { Size = 40, Width = Side, Height = -Side, Planes = 1, Bits = 32 };
        var picture = Win32.CreateDIBSection(dc, header, 0, out var bits, 0, 0);
        try
        {
            if (picture == 0) return null;
            var old = Win32.SelectObject(dc, picture);
            Win32.DrawIconEx(dc, 0, 0, info.Icon, Side, Side, 0, 0, 3);
            Win32.SelectObject(dc, old);
            var pixels = new byte[Side * Side * 4];
            Marshal.Copy(bits, pixels, 0, pixels.Length);
            return pixels;
        }
        finally
        {
            if (picture != 0) Win32.DeleteObject(picture);
            Win32.DeleteDC(dc);
            _ = Win32.ReleaseDC(0, screen);
            Win32.DestroyIcon(info.Icon);
        }
    }

    public static Bitmap? Icon(string path)
    {
        if (Pictures.TryGetValue(path, out var done)) return done;
        if (OperatingSystem.IsLinux()) return Pictures[path] = LinuxIcon(path);
        if (Pixels.GetValueOrDefault(path) is not { } pixels) return Pictures[path] = null;
        var b = new WriteableBitmap(new PixelSize(Side, Side), new Vector(96, 96), PixelFormat.Bgra8888, AlphaFormat.Premul);
        using (var frame = b.Lock())
            for (var y = 0; y < Side; y++) Marshal.Copy(pixels, y * Side * 4, frame.Address + y * frame.RowBytes, Side * 4);
        return Pictures[path] = b;
    }
}
