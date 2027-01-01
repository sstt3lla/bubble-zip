using System.Net.Sockets;
using System.Runtime.InteropServices;
using BubbleZip.Core;

namespace BubbleZip.Service;

// bubblezip-service: run by systemd as bubblezip.service. By hand, as root:
//   off        takes the protection down when the app does not open (`--wait`: from the list of apps, keeps the window)
//   uninstall  puts back everything Bubble Zip changed (the package calls it before it is removed)
static class Program
{
    const string Unit = "bubblezip.service", Reopen = "/run/bubblezip.reopen";

    static async Task<int> Main(string[] arguments)
    {
        try
        {
            switch (arguments.FirstOrDefault())
            {
                case "run": await Serve().ConfigureAwait(false); return 0;
                case "uninstall": await Uninstall().ConfigureAwait(false); return 0;
                case "off": Off(); Wait(arguments); return 0;
                default: Console.Error.WriteLine("bubblezip-service run | uninstall | off"); return 2;
            }
        }
        catch (UnauthorizedAccessException) { Console.Error.WriteLine("sudo bubblezip-service " + string.Join(' ', arguments)); Wait(arguments); return 1; }
        catch (Exception e) { Console.Error.WriteLine(e.Message); Wait(arguments); return 1; }
    }

    static void Wait(string[] arguments)
    {
        if (!arguments.Contains("--wait") || Console.IsInputRedirected) return;
        Console.WriteLine("\nPress Enter. Нажми Enter.");
        Console.ReadLine();
    }

    static async Task Serve()
    {
        Files.Prepare();
        using var stopping = new CancellationTokenSource();
        using var term = PosixSignalRegistration.Create(PosixSignal.SIGTERM, c => { c.Cancel = true; stopping.Cancel(); });
        using var stop = PosixSignalRegistration.Create(PosixSignal.SIGINT, c => { c.Cancel = true; stopping.Cancel(); });
        var protection = new Protection();
        _ = protection.Resume();
        // `apt upgrade` closed the app (see prerm): open it again, only as the icon.
        if (File.Exists(Reopen)) { File.Delete(Reopen); Native.StartForUser(Path.Combine(Files.App, ServiceProtocol.AppFile), "--background"); }
        var guard = Guard(protection, stopping.Token);
        await new SocketServer(protection).Run(stopping.Token).ConfigureAwait(false);
        await guard.ConfigureAwait(false);
        await protection.Suspend().WaitAsync(TimeSpan.FromSeconds(20)).ConfigureAwait(false);
    }

    /// <summary>On Linux another program can empty all tables of the firewall with one command. The wall is put back within seconds, also while the app is closed.</summary>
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

    static async Task Uninstall()
    {
        Os.Run("systemctl", ["stop", Unit], seconds: 40);
        if (Directory.Exists(Files.Root))
        {
            await new Protection().Uninstall().ConfigureAwait(false);
            Directory.Delete(Files.Root, true);
        }
        Wall.Remove();
    }

    /// <summary>Works without the service and without the app.</summary>
    static void Off()
    {
        var state = ServiceState.Load();
        state.On = false;
        if (Directory.Exists(Files.Root)) state.Save();
        Os.Run("systemctl", ["stop", Unit], seconds: 40);
        Wall.Remove();
        Os.Run("systemctl", ["start", Unit], seconds: 40);
        Console.WriteLine("Bubble Zip protection is off. Every app sees your real IP address until you turn it on again.");
        Console.WriteLine("Защита Bubble Zip выключена. Все приложения видят твой настоящий IP-адрес, пока не включишь её снова.");
    }
}

/// <summary>Answers the app of this very installation, started by somebody who is signed in here. The folder of the app can be
/// changed by root only.</summary>
sealed class SocketServer(Protection protection)
{
    static readonly string Client = Path.Combine(Files.App, ServiceProtocol.AppFile);

    public async Task Run(CancellationToken ct)
    {
        File.Delete(Files.Socket);
        using var listener = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
        listener.Bind(new UnixDomainSocketEndPoint(Files.Socket));
        // Anyone may knock; who is answered is decided below.
        File.SetUnixFileMode(Files.Socket, (UnixFileMode)0b110_110_110);
        listener.Listen(16);
        while (!ct.IsCancellationRequested)
        {
            try { var s = await listener.AcceptAsync(ct).ConfigureAwait(false); _ = Task.Run(() => Serve(s, ct), ct); }
            catch (OperationCanceledException) { break; }
            catch (SocketException e) { protection.Note($"channel: {e.Message}"); await Task.Delay(1000, CancellationToken.None).ConfigureAwait(false); }
        }
        File.Delete(Files.Socket);
    }

    async Task Serve(Socket socket, CancellationToken ct)
    {
        using var stream = new NetworkStream(socket, ownsSocket: true);
        try
        {
            var (pid, uid) = Native.Client(socket);
            var path = Native.ProcessPath(pid);
            if (path != Client || !Native.IsSignedIn(uid)) { protection.Note($"refused to answer {path ?? "an unknown program"}"); return; }
            var request = await ServiceProtocol.Read(stream, ct).ConfigureAwait(false);
            JsonValue answer;
            try { answer = await protection.Answer(request, uid == 0 ? null : $"{uid}").ConfigureAwait(false); }
            catch (Exception e) { answer = JsonValue.Obj(("error", e.Message)); }
            await ServiceProtocol.Write(stream, answer, ct).ConfigureAwait(false);
        }
        catch (Exception e) when (e is IOException or OperationCanceledException) { } // the app has left
        catch (Exception e) { protection.Note($"channel: {e.GetType().Name}: {e.Message}"); }
    }
}
