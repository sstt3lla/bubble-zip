using System.Net.Sockets;
using System.Runtime.InteropServices;
using BubbleZip.Core;

namespace BubbleZip.Service;

// BubbleZipService: run by systemd as `bubblezip.service`. By hand, as root:
//   off        takes the protection down when the app does not open (`sudo bubblezip off`)
//   uninstall  puts back everything Bubble Zip changed (the package calls it when it is removed)
// As the person: `autostart off|on name.desktop`, called by the service itself.
static class Program
{
    static async Task<int> Main(string[] arguments)
    {
        try
        {
            switch (arguments)
            {
                case []: await Serve().ConfigureAwait(false); return 0;
                case ["uninstall"]: await Uninstall().ConfigureAwait(false); return 0;
                case ["off"]: Off(); return 0;
                case ["autostart", var how, var name]:
                    return OtherPrograms.Autostart(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".config/autostart"), how == "on", name);
                default: Console.Error.WriteLine("BubbleZipService uninstall | off"); return 2;
            }
        }
        catch (Exception e) { Console.Error.WriteLine(e.Message); return 1; }
    }

    static async Task Serve()
    {
        using var stopping = new CancellationTokenSource();
        void Stop(PosixSignalContext c) { c.Cancel = true; stopping.Cancel(); }
        using var term = PosixSignalRegistration.Create(PosixSignal.SIGTERM, Stop);
        using var interrupt = PosixSignalRegistration.Create(PosixSignal.SIGINT, Stop);
        Files.Prepare();
        var protection = new Protection();
        var server = new SocketServer(protection);
        _ = protection.Resume();
        var guard = Guard(protection, stopping.Token);
        await server.Run(stopping.Token).ConfigureAwait(false);
        await guard.ConfigureAwait(false);
        await protection.Suspend().WaitAsync(TimeSpan.FromSeconds(20)).ConfigureAwait(false);
    }

    /// <summary>On Linux another program can empty the whole firewall with one command. The wall is back within seconds, also while the app is closed.</summary>
    static async Task Guard(Protection protection, CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                await Task.Delay(3000, ct).ConfigureAwait(false);
                if (!File.Exists(Files.Wall) || Wall.Holds()) continue;
                await protection.Answer(JsonValue.Obj(("op", "repair")), null).ConfigureAwait(false);
                if (File.Exists(Files.Wall)) protection.Note("the wall was gone and has been put back");
            }
            catch (OperationCanceledException) { }
            catch (Exception e) { protection.Note($"guard: {e.Message}"); }
        }
    }

    const string Unit = "bubblezip.service";

    static void Systemctl(string what) => Native.Run("systemctl", null, what, Unit);

    /// <summary>The package has stopped the service already.</summary>
    static async Task Uninstall()
    {
        Systemctl("stop");
        await new Protection().Uninstall().ConfigureAwait(false);
        Wall.Remove();
    }

    /// <summary>Works without the service and without the app.</summary>
    static void Off()
    {
        if (!Environment.IsPrivilegedProcess) throw new InvalidOperationException("Run it with sudo: sudo bubblezip off\nЗапусти через sudo: sudo bubblezip off");
        Wall.Remove();
        var state = ServiceState.Load();
        state.On = false;
        state.Save();
        Systemctl("stop");
        Wall.Remove(); // the service may have put it up again before it stopped
        Systemctl("start");
        Console.WriteLine("Bubble Zip protection is off. Every app sees your real IP address until you turn it on again.");
        Console.WriteLine("Защита Bubble Zip выключена. Все приложения видят твой настоящий IP-адрес, пока не включишь её снова.");
    }
}

/// <summary>Answers the app of this very installation and nobody else: other programs must not be able to
/// take the wall down. The folder of the app can be changed by root only.</summary>
sealed class SocketServer(Protection protection)
{
    static readonly string Client = Path.Combine(Files.App, ServiceProtocol.AppFile);

    public async Task Run(CancellationToken ct)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(ServiceProtocol.SocketPath)!);
        File.Delete(ServiceProtocol.SocketPath);
        using var listener = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
        listener.Bind(new UnixDomainSocketEndPoint(ServiceProtocol.SocketPath));
        // Everybody may knock: who it is the kernel says.
        File.SetUnixFileMode(ServiceProtocol.SocketPath, (UnixFileMode)0b110_110_110);
        listener.Listen(16);
        while (!ct.IsCancellationRequested)
        {
            Socket one;
            try { one = await listener.AcceptAsync(ct).ConfigureAwait(false); }
            catch (OperationCanceledException) { break; }
            catch (SocketException) { continue; }
            _ = Task.Run(() => Serve(one, ct), ct);
        }
        File.Delete(ServiceProtocol.SocketPath);
    }

    async Task Serve(Socket socket, CancellationToken ct)
    {
        await using var stream = new NetworkStream(socket, ownsSocket: true);
        try
        {
            var (path, person) = Native.Client(socket);
            if (!string.Equals(path, Client, StringComparison.Ordinal)) { protection.Note($"refused to answer {path}"); return; }
            var request = await ServiceProtocol.Read(stream, ct).ConfigureAwait(false);
            JsonValue answer;
            try { answer = await protection.Answer(request, person).ConfigureAwait(false); }
            catch (Exception e) { answer = JsonValue.Obj(("error", e.Message)); }
            await ServiceProtocol.Write(stream, answer, ct).ConfigureAwait(false);
        }
        catch (Exception e) when (e is IOException or OperationCanceledException) { } // the app has left
        catch (Exception e) { protection.Note($"channel: {e.GetType().Name}: {e.Message}"); }
    }
}
