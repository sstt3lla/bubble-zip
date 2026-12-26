using System.IO.Pipes;
using System.Security.AccessControl;
using System.Security.Principal;
using System.ServiceProcess;
using BubbleZip.Core;

namespace BubbleZip.Service;

// BubbleZipService.exe: run by Windows as the service `BubbleZip`. By hand, as administrator:
//   off        takes the protection down when the app does not open (`--wait`: from the Start menu, keeps the window)
//   install    registers and starts the service (the installer calls it)
//   uninstall  puts back everything Bubble Zip changed and removes the service
static class Program
{
    static async Task<int> Main(string[] arguments)
    {
        try
        {
            switch (arguments.FirstOrDefault())
            {
                case null: ServiceBase.Run(new WindowsService()); return 0;
                case "install": Install(); return 0;
                case "uninstall": await Uninstall().ConfigureAwait(false); return 0;
                case "off": Off(); Wait(arguments); return 0;
                default: Console.Error.WriteLine("BubbleZipService install | uninstall | off"); return 2;
            }
        }
        catch (Exception e) { Console.Error.WriteLine(e.Message); Wait(arguments); return 1; }
    }

    static void Wait(string[] arguments)
    {
        if (!arguments.Contains("--wait")) return;
        Console.WriteLine("\nPress any key. Нажми любую клавишу.");
        Console.ReadKey(true);
    }

    static void Sc(params string[] arguments)
    {
        var code = OtherPrograms.Run("sc.exe", arguments);
        if (code != 0) throw new InvalidOperationException($"sc {arguments[0]}: {code}");
    }

    static bool Exists() => ServiceController.GetServices().Any(s => s.ServiceName == ServiceProtocol.ServiceName);

    static void Install()
    {
        Files.Prepare();
        var program = $"\"{Path.Combine(Files.App, "BubbleZipService.exe")}\"";
        Sc(Exists() ? "config" : "create", ServiceProtocol.ServiceName, "binPath=", program, "start=", "auto", "DisplayName=", "Bubble Zip");
        Sc("description", ServiceProtocol.ServiceName, "Keeps the Bubble Zip protection up.");
        Sc("failure", ServiceProtocol.ServiceName, "reset=", "60", "actions=", "restart/1000/restart/5000/restart/10000");
        using var service = new ServiceController(ServiceProtocol.ServiceName);
        if (service.Status == ServiceControllerStatus.Stopped) service.Start();
        service.WaitForStatus(ServiceControllerStatus.Running, TimeSpan.FromSeconds(30));
    }

    static void Stop()
    {
        if (!Exists()) return;
        using var service = new ServiceController(ServiceProtocol.ServiceName);
        if (service.Status == ServiceControllerStatus.Stopped) return;
        service.Stop();
        service.WaitForStatus(ServiceControllerStatus.Stopped, TimeSpan.FromSeconds(30));
    }

    static async Task Uninstall()
    {
        Stop();
        await new Protection().Uninstall().ConfigureAwait(false);
        if (Exists()) Sc("delete", ServiceProtocol.ServiceName);
        if (Directory.Exists(Files.Root)) Directory.Delete(Files.Root, true);
    }

    /// <summary>Works without the service and without the app.</summary>
    static void Off()
    {
        var state = ServiceState.Load();
        state.On = false;
        state.Save();
        Stop();
        Wall.Remove();
        if (Exists()) Sc("start", ServiceProtocol.ServiceName);
        Console.OutputEncoding = System.Text.Encoding.UTF8;
        Console.WriteLine("Bubble Zip protection is off. Every app sees your real IP address until you turn it on again.");
        Console.WriteLine("Защита Bubble Zip выключена. Все приложения видят твой настоящий IP-адрес, пока не включишь её снова.");
    }
}

sealed class WindowsService : ServiceBase
{
    readonly CancellationTokenSource stopping = new();
    Protection? protection;

    public WindowsService()
    {
        ServiceName = ServiceProtocol.ServiceName;
        CanShutdown = true;
    }

    protected override void OnStart(string[] args)
    {
        Files.Prepare();
        protection = new();
        _ = protection.Resume();
        _ = Task.Run(() => new PipeServer(protection).Run(stopping.Token));
    }

    protected override void OnStop()
    {
        stopping.Cancel();
        protection?.Suspend().Wait(TimeSpan.FromSeconds(20));
    }

    protected override void OnShutdown() => OnStop();
}

/// <summary>Answers the app of this very installation and nobody else: other programs must not be able to
/// take the wall down. The folder of the app can be changed by administrators only.</summary>
sealed class PipeServer(Protection protection)
{
    static readonly string Client = Path.Combine(Files.App, ServiceProtocol.AppFile);

    static NamedPipeServerStream Open(bool first)
    {
        var security = new PipeSecurity();
        void Rule(WellKnownSidType who, PipeAccessRights rights, AccessControlType type) => security.AddAccessRule(new(new SecurityIdentifier(who, null), rights, type));
        Rule(WellKnownSidType.NetworkSid, PipeAccessRights.FullControl, AccessControlType.Deny);
        Rule(WellKnownSidType.LocalSystemSid, PipeAccessRights.FullControl, AccessControlType.Allow);
        Rule(WellKnownSidType.InteractiveSid, PipeAccessRights.ReadWrite, AccessControlType.Allow);
        Rule(WellKnownSidType.BuiltinAdministratorsSid, PipeAccessRights.ReadWrite, AccessControlType.Allow);
        // The first one must be ours: a program that took the name earlier would get the passwords.
        return NamedPipeServerStreamAcl.Create(ServiceProtocol.PipeName, PipeDirection.InOut, NamedPipeServerStream.MaxAllowedServerInstances,
            PipeTransmissionMode.Byte, PipeOptions.Asynchronous | (first ? PipeOptions.FirstPipeInstance : 0), 0, 0, security);
    }

    public async Task Run(CancellationToken ct)
    {
        var pipe = await OpenFirst(ct).ConfigureAwait(false);
        while (!ct.IsCancellationRequested)
        {
            try { await pipe.WaitForConnectionAsync(ct).ConfigureAwait(false); }
            catch (IOException) { pipe.Dispose(); pipe = Open(first: false); continue; }
            catch (OperationCanceledException) { break; }
            var connected = pipe;
            pipe = Open(first: false); // before the old one closes, so the name is never free
            _ = Task.Run(() => Serve(connected, ct), ct);
        }
        pipe.Dispose();
    }

    async Task<NamedPipeServerStream> OpenFirst(CancellationToken ct)
    {
        while (true)
            try { return Open(first: true); }
            catch (Exception e) when (e is UnauthorizedAccessException or IOException) { protection.Note($"channel is taken: {e.Message}"); await Task.Delay(1000, ct).ConfigureAwait(false); }
    }

    async Task Serve(NamedPipeServerStream pipe, CancellationToken ct)
    {
        await using var _ = pipe.ConfigureAwait(false);
        try
        {
            var (path, sid) = Native.Client(pipe);
            if (!string.Equals(path, Client, StringComparison.OrdinalIgnoreCase)) { protection.Note($"refused to answer {path}"); return; }
            var request = await ServiceProtocol.Read(pipe, ct).ConfigureAwait(false);
            JsonValue answer;
            try { answer = await protection.Answer(request, sid).ConfigureAwait(false); }
            catch (Exception e) { answer = JsonValue.Obj(("error", e.Message)); }
            await ServiceProtocol.Write(pipe, answer, ct).ConfigureAwait(false);
            pipe.WaitForPipeDrain();
        }
        catch (Exception e) when (e is IOException or OperationCanceledException) { } // the app has left
        catch (Exception e) { protection.Note($"channel: {e.GetType().Name}: {e.Message}"); }
    }
}
