using System.Diagnostics;
using System.IO.Pipes;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;

namespace BubbleZip.Core;

/// <summary>Asks the background service.</summary>
public static class ServiceClient
{
    public static readonly TimeSpan Patience = TimeSpan.FromMinutes(3);

    /// <summary>What the pipe said, for a report: the person reads a plain text instead.</summary>
    public static string? LastError { get; private set; }

    public static CoreException Unavailable => new(L("The Bubble Zip service does not answer. Restart the PC; if that does not help, install Bubble Zip again."));

    public static async Task<JsonValue> Call(string op, params (string, JsonValue?)[] arguments)
    {
        var request = JsonValue.Obj([("op", op), ("lang", Localizer.Language == AppLanguage.Ru ? "ru" : "en"), .. arguments]);
        JsonValue answer;
        try
        {
            using var limit = new CancellationTokenSource(Patience);
            if (OperatingSystem.IsLinux())
            {
                using var socket = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
                await socket.ConnectAsync(new UnixDomainSocketEndPoint(ServiceProtocol.SocketPath), limit.Token).ConfigureAwait(false);
                await using var stream = new NetworkStream(socket);
                await ServiceProtocol.Write(stream, request, limit.Token).ConfigureAwait(false);
                answer = await ServiceProtocol.Read(stream, limit.Token).ConfigureAwait(false);
                return answer["error"]?.Str is { } refusal ? throw new CoreException(refusal) : answer;
            }
            using var pipe = new NamedPipeClientStream(".", ServiceProtocol.PipeName, PipeDirection.InOut, PipeOptions.Asynchronous);
            await pipe.ConnectAsync(3000, limit.Token).ConfigureAwait(false);
            uint session = 0;
            // Services live in session 0: another program that took the name cannot get the passwords.
            if (OperatingSystem.IsWindows() && !(GetNamedPipeServerSessionId(pipe.SafePipeHandle.DangerousGetHandle(), out session) && session == 0)) throw new IOException($"the pipe belongs to session {session}, error {Marshal.GetLastPInvokeError()}");
            await ServiceProtocol.Write(pipe, request, limit.Token).ConfigureAwait(false);
            answer = await ServiceProtocol.Read(pipe, limit.Token).ConfigureAwait(false);
        }
        catch (Exception e) when (e is IOException or SocketException or TimeoutException or OperationCanceledException or UnauthorizedAccessException) { LastError = $"{e.GetType().Name}: {e.Message}"; throw Unavailable; }
        return answer["error"]?.Str is { } error ? throw new CoreException(error) : answer;
    }

    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetNamedPipeServerSessionId(nint pipe, out uint session);
}

/// <summary>The real engine: steps with full rights go to the service, live data comes from sing-box's own API.</summary>
public sealed class SystemEngine(Func<string> clashSecret, string engineFolder, string? updateRepository, string home) : IProtectionEngine
{
    readonly ClashApi clash = new(clashSecret);
    readonly Lock gate = new();
    TrafficMemory memory = new();
    CheckRun? offline;
    volatile bool running;

    public bool IsSandbox => false;

    // MARK: status and actions

    public async Task<SystemSnapshot> Snapshot()
    {
        JsonValue s;
        try { s = await ServiceClient.Call("status").ConfigureAwait(false); }
        catch (CoreException) { return new() { ServiceReady = false, Running = running }; }
        bool Is(string name) => s[name]?.Bool == true;
        running = Is("running");
        return new()
        {
            Installed = Is("installed"), TurnedOn = Is("on"), Running = running, TunnelUp = Is("tunnel"),
            WallUp = Is("wall"), WallMissing = Is("on") && !Is("wall"), LogSize = (long)(s["logSize"]?.Num ?? 0),
        };
    }

    /// <summary>The rule databases go along: the service never reads files of the person's own folders.</summary>
    static (string, JsonValue?)[] WithRules(byte[] config, bool check)
    {
        var files = new List<(string, JsonValue?)>();
        foreach (var set in ServiceConfig.Decode(config).SingBox["route"]?["rule_set"]?.Items ?? [])
            if (set["path"]?.Str is { } path && File.Exists(path)) files.Add((Path.GetFileName(path), Convert.ToBase64String(File.ReadAllBytes(path))));
        return [("config", Convert.ToBase64String(config)), ("rules", JsonValue.Obj([.. files])), ("check", check)];
    }

    async Task Begin(byte[] config, bool check)
    {
        await EndOfflineProbe().ConfigureAwait(false);
        lock (gate) memory = new();
        await ServiceClient.Call("start", WithRules(config, check)).ConfigureAwait(false);
        running = true;
    }

    public Task Install(byte[] config) => Begin(config, check: true);
    public Task Start(byte[] config) => Begin(config, check: false);
    public async Task Stop() { await ServiceClient.Call("stop").ConfigureAwait(false); running = false; }
    public Task Apply(byte[] config) => ServiceClient.Call("apply", WithRules(config, false));
    public Task RaiseWall() => ServiceClient.Call("wall");
    public Task RepairLeakProtection() => ServiceClient.Call("repair");
    public async Task<IReadOnlyList<string>> Log(int lines) => (await ServiceClient.Call("log", ("lines", lines)).ConfigureAwait(false))["lines"]?.StringItems ?? [];
    public Task ClearLog() => ServiceClient.Call("clearLog");
    public async Task Uninstall() { await ServiceClient.Call("reset").ConfigureAwait(false); running = false; }
    public Task InstallUpdate(string path, string version, string signature) =>
        ServiceClient.Call("update", ("path", path), ("version", version), ("signature", signature));

    // MARK: live data

    /// <summary>Measured by sing-box only: a request of the app's own would leave from the real address.</summary>
    public async Task<int?> Latency(string tag, string? host = null) => running ? await clash.Delay(tag).ConfigureAwait(false) : null;
    public Task<TrafficSnapshot?> Traffic() { TrafficMemory m; lock (gate) m = memory; return clash.Traffic(m); }
    public async Task<IReadOnlyList<LiveConnection>> LiveConnections() => running ? await clash.Connections().ConfigureAwait(false) : [];
    public Task<string?> CurrentServer(string group) => clash.Now(group);

    public async Task SelectServer(string id, string group, bool closingOld)
    {
        await clash.Select(id, group).ConfigureAwait(false);
        if (closingOld) await clash.CloseConnections(group).ConfigureAwait(false);
    }

    // MARK: the app's own short-lived engines

    sealed record CheckRun(Process SingBox, Process? Xray)
    {
        public bool IsRunning => !SingBox.HasExited;
        public void Stop()
        {
            foreach (var p in new[] { SingBox, Xray }.OfType<Process>())
            {
                try { if (!p.HasExited) p.Kill(); } catch (InvalidOperationException) { }
                p.Dispose();
            }
        }
    }

    /// <summary>Runs `config` beside the service. It goes in through standard input: passwords are not written to disk.</summary>
    CheckRun StartCheck(byte[] config)
    {
        var service = ServiceConfig.Decode(config);
        Process Launch(string file, string[] arguments, JsonValue input)
        {
            var path = Path.Combine(engineFolder, file);
            if (!File.Exists(path)) throw new CoreException(LF($"{file} is missing from the app. Install Bubble Zip again."));
            var p = Process.Start(new ProcessStartInfo(path, arguments)
            {
                UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = Path.GetTempPath(),
                RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            })!;
            p.OutputDataReceived += (_, _) => { };
            p.ErrorDataReceived += (_, _) => { };
            p.BeginOutputReadLine();
            p.BeginErrorReadLine();
            p.StandardInput.BaseStream.Write(input.Encode(pretty: false));
            p.StandardInput.Close();
            return p;
        }
        static string Name(string file) => OperatingSystem.IsWindows() ? file + ".exe" : file;
        var singBox = Launch(Name("sing-box"), ["run", "-c", "stdin"], service.SingBox);
        try { return new(singBox, service.Xray is { } xray ? Launch(Name("xray"), ["run", "-config", "stdin:"], xray) : null); }
        catch { new CheckRun(singBox, null).Stop(); throw; }
    }

    /// <summary>The programs next to the app check the servers as the user, without the service or the network.</summary>
    public Task<Dictionary<string, string>> RefusedServers(IReadOnlyDictionary<string, JsonValue> outbounds) => Task.Run(() =>
    {
        string? Ask(string file, string[] arguments, JsonValue config)
        {
            using var p = Process.Start(new ProcessStartInfo(Path.Combine(engineFolder, OperatingSystem.IsWindows() ? file + ".exe" : file), arguments)
            {
                UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = Path.GetTempPath(),
                RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            })!;
            var (output, error) = (p.StandardOutput.ReadToEndAsync(), p.StandardError.ReadToEndAsync());
            // A program that quits before it has read everything still says why.
            try { p.StandardInput.BaseStream.Write(config.Encode(pretty: false)); p.StandardInput.Close(); } catch (IOException) { }
            if (!p.WaitForExit(20_000)) { p.Kill(); throw new TimeoutException(); }
            var said = error.Result.Trim();
            return p.ExitCode == 0 ? null : said.Length > 0 ? said : output.Result.Trim();
        }
        try
        {
            return ServerCheck.Refused(outbounds, c => Ask("sing-box", ["check", "-c", "stdin"], c), c => Ask("xray", ["run", "-test", "-config", "stdin:"], c));
        }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or IOException or InvalidOperationException or TimeoutException) { return []; }
    });

    /// <summary>Loopback answers at once: a listener or nobody.</summary>
    static bool IsListening(int port)
    {
        using var s = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp);
        try { return s.ConnectAsync(IPAddress.Loopback, port).Wait(500) && s.Connected; } catch (AggregateException) { return false; }
    }

    public async Task<bool> RunSafeTest(byte[] config, Action<TestStep> update)
    {
        void Step(TestStep.StepKind kind, StepState state, string? detail = null) => update(new(kind, state, detail));
        const TestStep.StepKind first = TestStep.StepKind.ProxyResponds, second = TestStep.StepKind.AddressChanges, third = TestStep.StepKind.EncryptedDns;
        Step(first, StepState.Running);
        CheckRun check;
        try { check = await Ready(config).ConfigureAwait(false); }
        catch (Exception e) when (e is CoreException or System.ComponentModel.Win32Exception or IOException) { Step(first, StepState.Failed, e.Message); return false; }
        try
        {
            var clock = Stopwatch.StartNew();
            string? address = null;
            foreach (var url in IpPassport.SelfLookups)
            {
                try { address = IpPassport.ExitIp(await Get(url, KitExporter.TestPort, TimeSpan.FromSeconds(12), default).ConfigureAwait(false)); } catch (Exception e) when (IsNetwork(e)) { }
                if (address is not null) break;
                clock.Restart();
            }
            if (address is null) { Step(first, StepState.Failed, L("The connection did not answer. Check the address, the password or the link.")); return false; }
            Step(first, StepState.Passed, LF($"{(int)clock.ElapsedMilliseconds} ms"));
            // Only the exit address: the real one is never asked for or shown.
            Step(second, StepState.Passed, LF($"Sites see {address}"));
            Step(third, StepState.Running);
            // A name asked through SOCKS is looked up by sing-box over DNS-over-HTTPS.
            try { await Get("https://www.cloudflare.com/cdn-cgi/trace", KitExporter.TestPort, TimeSpan.FromSeconds(12), default).ConfigureAwait(false); }
            catch (Exception e) when (IsNetwork(e)) { Step(third, StepState.Failed, L("Names could not be resolved through the connection.")); return false; }
            Step(third, StepState.Passed);
            return true;
        }
        finally { check.Stop(); }
    }

    async Task<CheckRun> Ready(byte[] config)
    {
        if (IsListening(KitExporter.TestPort)) throw new CoreException(L("Another check is running. Try again in a moment."));
        var check = StartCheck(config);
        for (var i = 0; i < 60 && check.IsRunning; i++)
        {
            if (IsListening(KitExporter.TestPort)) return check;
            await Task.Delay(100).ConfigureAwait(false);
        }
        check.Stop();
        throw new CoreException(L("The check could not start: the connection settings were rejected."));
    }

    public async Task BeginOfflineProbe(byte[] config)
    {
        await EndOfflineProbe().ConfigureAwait(false);
        // Tied to the network card, it would hit the wall of a running protection; untied, it goes through the tunnel.
        if (running && ServiceConfig.Decode(config) is var c && c.SingBox["route"] is { } route)
            config = (c with { SingBox = c.SingBox.With("route", route.With("auto_detect_interface", false)) }).Encoded();
        var check = await Ready(config).ConfigureAwait(false);
        lock (gate) offline = check;
    }

    public Task EndOfflineProbe()
    {
        CheckRun? old;
        lock (gate) { old = offline; offline = null; }
        old?.Stop();
        return Task.CompletedTask;
    }

    // MARK: requests

    static bool IsNetwork(Exception e) => e is HttpRequestException or TaskCanceledException or HttpStatusException or IOException;

    static HttpClient Client(int? port, TimeSpan timeout, string agent)
    {
        // Never through a proxy set in Windows: only through our own port, or directly while protection is off.
        var http = new HttpClient(new SocketsHttpHandler
        {
            UseCookies = false, AutomaticDecompression = DecompressionMethods.All,
            UseProxy = port is not null, Proxy = port is { } p ? new WebProxy($"socks5://127.0.0.1:{p}") : null,
        }) { Timeout = timeout };
        http.DefaultRequestHeaders.TryAddWithoutValidation("User-Agent", agent);
        return http;
    }

    static async Task<byte[]> Get(string url, int port, TimeSpan timeout, CancellationToken ct)
    {
        // A plain client name: nothing about the person goes into the request.
        using var http = Client(port, timeout, OperatingSystem.IsLinux() ? "Mozilla/5.0 (X11; Linux x86_64) BubbleZip" : "Mozilla/5.0 (Windows NT 10.0; Win64; x64) BubbleZip");
        return await Read(http, url, ct).ConfigureAwait(false);
    }

    static async Task<byte[]> Read(HttpClient http, string url, CancellationToken ct)
    {
        using var answer = await http.GetAsync(url, ct).ConfigureAwait(false);
        if (!answer.IsSuccessStatusCode) throw new HttpStatusException((int)answer.StatusCode);
        return await answer.Content.ReadAsByteArrayAsync(ct).ConfigureAwait(false);
    }

    /// <summary>Proxy first, then the VPN. Directly only when protection was never set up or the person turned it off:
    /// if the engines stopped by themselves, the wall closes a direct request anyway.</summary>
    async Task<T> Attempt<T>(string agent, Func<HttpClient, Task<T>> body, CancellationToken ct)
    {
        Exception? last = null;
        foreach (var port in running ? new int?[] { KitExporter.ProbeProxyPort, KitExporter.ProbeVpnPort } : [null])
        {
            using var http = Client(port, TimeSpan.FromSeconds(30), agent);
            try { return await body(http).ConfigureAwait(false); }
            catch (Exception e) when (IsNetwork(e) && !ct.IsCancellationRequested) { last = e; }
        }
        throw last is HttpStatusException ? last : new CoreException(L("The server did not answer. Check the connection and try again."));
    }

    public Task<byte[]> Fetch(string url, CancellationToken ct = default) => Attempt("BubbleZip/1.0 (sing-box)", http => Read(http, url, ct), ct);

    public Task Download(string url, string path, IProgress<double>? progress = null, CancellationToken ct = default) => Attempt("BubbleZip/1.0", async http =>
    {
        using var answer = await http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false);
        if (!answer.IsSuccessStatusCode) throw new HttpStatusException((int)answer.StatusCode);
        var total = answer.Content.Headers.ContentLength;
        await using var input = await answer.Content.ReadAsStreamAsync(ct).ConfigureAwait(false);
        await using var output = File.Create(path);
        var buffer = new byte[1 << 17];
        long done = 0;
        for (int n; (n = await input.ReadAsync(buffer, ct).ConfigureAwait(false)) > 0;)
        {
            await output.WriteAsync(buffer.AsMemory(0, n), ct).ConfigureAwait(false);
            done += n;
            if (total is > 0) progress?.Report((double)done / total.Value);
        }
        return true;
    }, ct);

    /// <summary>Panels (Remnawave, Marzban, 3x-ui…) pick the format from the client name, and many refuse
    /// unknown clients or ones without a device id.</summary>
    public Task<byte[]> FetchSubscription(string url, string deviceId, CancellationToken ct = default) => Attempt("Happ/2.7.0", http =>
    {
        foreach (var (name, value) in new[] { ("Accept", "*/*"), ("x-hwid", deviceId), ("x-device-os", OperatingSystem.IsLinux() ? "Linux" : "Windows"), ("x-ver-os", Environment.OSVersion.Version.ToString(3)), ("x-device-model", "PC") })
            http.DefaultRequestHeaders.TryAddWithoutValidation(name, value);
        return Read(http, url, ct);
    }, ct);

    static readonly TimeSpan ProbePatience = TimeSpan.FromSeconds(10);

    public Task<byte[]> Probe(string url, RouteTarget via, CancellationToken ct = default)
    {
        bool own;
        lock (gate) own = offline is not null;
        return Get(url, own ? KitExporter.TestPort : via == RouteTarget.Vpn ? KitExporter.ProbeVpnPort : KitExporter.ProbeProxyPort, ProbePatience, ct);
    }

    public Task BeginServerProbe(string server) => clash.Select(server, KitExporter.VpnCheckTag);
    public Task<byte[]> ProbeServer(string url, CancellationToken ct = default) => Get(url, KitExporter.CheckPort, ProbePatience, ct);

    public async Task<ReleaseInfo?> CheckForUpdate(string currentVersion)
    {
        if (string.IsNullOrEmpty(updateRepository)) return null;
        var answer = await Fetch(UpdateChecker.LatestUrl(updateRepository)).ConfigureAwait(false);
        return UpdateChecker.Release(JsonValue.Parse(answer), currentVersion, RuntimeInformation.OSArchitecture == Architecture.Arm64 ? "arm64" : "x64");
    }

    // MARK: compatibility

    public async Task<IReadOnlyList<CompatibilityFinding>> InspectCompatibility()
    {
        var answer = await ServiceClient.Call("inspect").ConfigureAwait(false);
        var facts = ServiceProtocol.UnpackFacts(answer["facts"]?.Str ?? "{}");
        return CompatibilityReport.Findings(facts with { Kit = KitInstall.Find(home, answer["kitTask"]?.Bool == true) });
    }

    public async Task Fix(CompatibilityFinding finding)
    {
        switch (finding.Kind)
        {
            case FindingKind.Kit { Install.TaskInstalled: true }: await ServiceClient.Call("fix", ("what", "kit")).ConfigureAwait(false); break;
            case FindingKind.ForeignSingBox: await ServiceClient.Call("fix", ("what", "singbox")).ConfigureAwait(false); break;
            case FindingKind.VpnApp app: await ServiceClient.Call("fix", ("what", "app"), ("name", app.Program.Name)).ConfigureAwait(false); break;
            case FindingKind.PortBusy busy: await ServiceClient.Call("fix", ("what", "port"), ("port", busy.Port)).ConfigureAwait(false); break;
            case FindingKind.OldGuard: await ServiceClient.Call("fix", ("what", "oldguard")).ConfigureAwait(false); break;
            case FindingKind.OpenFirewall: await ServiceClient.Call("fix", ("what", "firewall")).ConfigureAwait(false); break;
            case FindingKind.SystemProxy:
                await ServiceClient.Call("fix", ("what", "proxy")).ConfigureAwait(false);
                // Programs that are already open notice only after this.
                if (OperatingSystem.IsWindows()) { InternetSetOptionW(0, 39, 0, 0); InternetSetOptionW(0, 37, 0, 0); }
                break;
            case FindingKind.SystemVpn vpn:
                var (program, arguments) = OperatingSystem.IsLinux() ? ("nmcli", new[] { "connection", "down", "id", vpn.Name }) : ("rasdial.exe", [vpn.Name, "/disconnect"]);
                using (var p = Process.Start(new ProcessStartInfo(program, arguments) { UseShellExecute = false, CreateNoWindow = true })!)
                {
                    await p.WaitForExitAsync().ConfigureAwait(false);
                    if (p.ExitCode != 0) throw new CoreException(LF($"“{vpn.Name}” could not be disconnected. Turn it off in Windows Settings → Network → VPN."));
                }
                break;
        }
    }

    [DllImport("wininet.dll")] static extern bool InternetSetOptionW(nint handle, int option, nint buffer, int size);
}
