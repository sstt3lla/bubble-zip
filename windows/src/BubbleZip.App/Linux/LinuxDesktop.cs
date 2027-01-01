using System.ComponentModel;
using System.Diagnostics;
using System.Net.Sockets;
using Avalonia.Input;
using Avalonia.Input.Platform;
using Avalonia.Threading;
using BubbleZip.Core;

namespace BubbleZip.App;

/// <summary>What the app asks of the Linux desktop.</summary>
static class LinuxDesktop
{
    /// <summary>A program of the system; a missing one is the same as a failed one.</summary>
    public static (int Code, string Text) Run(string file, params string[] arguments)
    {
        try
        {
            using var p = Process.Start(new ProcessStartInfo(file, arguments) { UseShellExecute = false, RedirectStandardOutput = true, RedirectStandardError = true });
            if (p is null) return (-1, "");
            p.ErrorDataReceived += (_, _) => { };
            p.BeginErrorReadLine();
            var text = p.StandardOutput.ReadToEnd();
            p.WaitForExit();
            return (p.ExitCode, text);
        }
        catch (Win32Exception) { return (-1, ""); }
    }

    // MARK: opening at login

    static string AutostartFile => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "autostart", "bubble-zip.desktop");

    internal static string AutostartText(string program) =>
        $"[Desktop Entry]\nType=Application\nName=Bubble Zip\nExec=\"{program}\" --background\nIcon=bubble-zip\nX-GNOME-Autostart-enabled=true\n";

    public static void OpenAtLogin(bool on)
    {
        if (!on) { File.Delete(AutostartFile); return; }
        Directory.CreateDirectory(Path.GetDirectoryName(AutostartFile)!);
        File.WriteAllText(AutostartFile, AutostartText(Environment.ProcessPath!));
    }

    // MARK: clipboard

    static int copies;

    /// <summary>A secret is gone from the clipboard after 30 seconds, unless something else was copied since.</summary>
    public static async void Copy(IClipboard? clipboard, string text, bool secret)
    {
        if (clipboard is null) return;
        var mine = ++copies;
        try
        {
            await clipboard.SetTextAsync(text);
            if (!secret) return;
            await Task.Delay(TimeSpan.FromSeconds(30));
            if (mine == copies && await clipboard.TryGetTextAsync() == text) await clipboard.ClearAsync();
        }
        catch (Exception e) when (e is TimeoutException or InvalidOperationException) { } // the desktop did not give the clipboard
    }
}

/// <summary>One copy of the app: a locked file, and a socket by which the second asks the first to show its window.</summary>
sealed class LinuxInstance : IDisposable
{
    readonly FileStream file;
    readonly Socket listener;
    readonly string socket;

    LinuxInstance(FileStream file, Socket listener, string socket) => (this.file, this.listener, this.socket) = (file, listener, socket);

    /// <summary>The folder of the session is for this person only; without one the folder of the app's data is.</summary>
    static string Folder(string data) => Environment.GetEnvironmentVariable("XDG_RUNTIME_DIR") is { Length: > 0 } d && Directory.Exists(d) ? d : data;

    public static LinuxInstance? Take(string name, string data, bool show)
    {
        Directory.CreateDirectory(data);
        var at = Path.Combine(Folder(data), name);
        FileStream file;
        try { file = new(at + ".lock", FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None); }
        catch (IOException)
        {
            if (!show) return null;
            try
            {
                using var s = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
                s.Connect(new UnixDomainSocketEndPoint(at + ".sock"));
            }
            catch (SocketException) { }
            return null;
        }
        File.Delete(at + ".sock");
        var listener = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
        listener.Bind(new UnixDomainSocketEndPoint(at + ".sock"));
        listener.Listen(4);
        return new(file, listener, at + ".sock");
    }

    public async void OnShow(Action act)
    {
        try { while (true) { using var s = await listener.AcceptAsync(); act(); } }
        catch (Exception e) when (e is SocketException or ObjectDisposedException) { } // the app is closing
    }

    public void Dispose() { listener.Dispose(); File.Delete(socket); file.Dispose(); }
}
