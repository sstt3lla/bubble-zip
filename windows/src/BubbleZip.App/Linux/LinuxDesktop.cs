using System.Net.Sockets;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Input.Platform;
using BubbleZip.Core;

namespace BubbleZip.App;

/// <summary>What the app asks of a Linux desktop beside its windows.</summary>
static class LinuxDesktop
{
    /// <summary>The entry in ~/.config/autostart that GNOME, KDE and others read at sign-in.</summary>
    public static void OpenAtLogin(bool on)
    {
        var folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "autostart");
        var file = Path.Combine(folder, "bubble-zip.desktop");
        if (!on) { if (File.Exists(file)) File.Delete(file); return; }
        Directory.CreateDirectory(folder);
        File.WriteAllText(file, $"[Desktop Entry]\nType=Application\nName=Bubble Zip\nIcon=bubble-zip\nExec=\"{Environment.ProcessPath}\" --background\nX-GNOME-Autostart-enabled=true\n");
    }

    static IClipboard? Clipboard => (Avalonia.Application.Current?.ApplicationLifetime as IClassicDesktopStyleApplicationLifetime)?.Windows is { Count: > 0 } windows
        ? (windows.FirstOrDefault(w => w.IsActive) ?? windows[0]).Clipboard : null;

    public static async void Copy(string text) { if (Clipboard is { } c) await c.SetTextAsync(text); }

    /// <summary>Gone after 30 seconds, unless something else was copied since.</summary>
    public static async void CopySecret(string text)
    {
        if (Clipboard is not { } c) return;
        await c.SetTextAsync(text);
        await Task.Delay(TimeSpan.FromSeconds(30));
        try { if (await c.TryGetTextAsync() == text) await c.ClearAsync(); }
        catch (Exception e) when (e is InvalidOperationException or TimeoutException) { } // the window is closed, and its clipboard with it
    }

    // MARK: one copy of the app

    static string RuntimeFolder(LaunchOptions o)
    {
        var folder = Environment.GetEnvironmentVariable("XDG_RUNTIME_DIR") is { Length: > 0 } run && Directory.Exists(run) ? run
            : o.DataFolder ?? (o.Sandbox ? DataStore.SandboxDirectory : DataStore.DefaultDirectory);
        Directory.CreateDirectory(folder);
        return folder;
    }

    /// <summary>The lock goes away with the process, however it ends. Null: another copy runs and has been asked to show its window.</summary>
    public static (IDisposable Lock, Action<Action> Listen)? Take(LaunchOptions o, string name)
    {
        var at = Path.Combine(RuntimeFolder(o), "bubble-zip-" + name);
        FileStream file;
        try { file = new(at + ".lock", FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None); }
        catch (IOException)
        {
            if (o.Background) return null;
            try { using var s = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified); s.Connect(new UnixDomainSocketEndPoint(at + ".sock")); } catch (SocketException) { }
            return null;
        }
        File.Delete(at + ".sock");
        var door = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
        door.Bind(new UnixDomainSocketEndPoint(at + ".sock"));
        door.Listen(4);
        return (new Both(door, file), show => _ = Task.Run(async () =>
        {
            try { while (true) { (await door.AcceptAsync().ConfigureAwait(false)).Dispose(); show(); } }
            catch (Exception e) when (e is SocketException or ObjectDisposedException) { }
        }));
    }

    sealed class Both(IDisposable a, IDisposable b) : IDisposable { public void Dispose() { a.Dispose(); b.Dispose(); } }
}
