using System.Diagnostics;
using System.Net;
using System.Text.RegularExpressions;
using BubbleZip.Core;

namespace BubbleZip.Service;

/// <summary>Everything the app may ask for. One step at a time, in full.</summary>
sealed partial class Protection
{
    readonly ServiceTurn turn = new();
    readonly ServiceState state = ServiceState.Load();
    readonly LogFile log = new(Files.Log);
    readonly Engines engines;

    public Protection()
    {
        engines = new(log);
        _ = Task.Run(FollowNames);
    }

    public void Note(string line) => log.Add($"[Bubble Zip] {line}");

    /// <summary>At the start of Windows and after an update. The wall already stands: its filters are Windows' own.</summary>
    public Task Resume() => turn.Take(false, async () =>
    {
        if (state.ReopenApp)
        {
            state.ReopenApp = false;
            state.Save();
#if !LINUX
            Native.StartForUser(Path.Combine(Files.App, ServiceProtocol.AppFile), "");
#endif
        }
        if (!state.On) return true;
        try
        {
            Files.RefreshEngines();
            await Run(ServiceConfig.Decode(await File.ReadAllBytesAsync(Files.Config).ConfigureAwait(false))).ConfigureAwait(false);
        }
        catch (Exception e) { log.Add($"[Bubble Zip] start: {e.Message}"); }
        return true;
    });

    /// <summary>The service stops (shutdown, update); the wall stays.</summary>
    public Task Suspend() => turn.Take(true, async () =>
    {
        await engines.Stop().ConfigureAwait(false);
        log.Close();
        return true;
    });

    public Task<JsonValue> Answer(JsonValue request, string? sid)
    {
        var op = request["op"]?.Str ?? "";
        if (op == "status") return Task.FromResult(Status());
        if (op == "log") return Task.FromResult(JsonValue.Obj(("lines", JsonValue.Strings(log.Tail(request["lines"]?.Int ?? 200)))));
        return turn.Take(op is "stop" or "reset", async () =>
        {
            // Texts go to the person, so they are in the language of the app.
            Localizer.Choice = request["lang"]?.Str == "ru" ? AppLanguage.Ru : AppLanguage.En;
            try
            {
                switch (op)
                {
                    case "start": await Start(request, check: request["check"]?.Bool == true).ConfigureAwait(false); break;
                    case "apply": await Apply(request).ConfigureAwait(false); break;
                    case "stop": await TurnOff().ConfigureAwait(false); break;
                    case "repair": if (state.On) RaiseWall(); break;
                    case "wall": RaiseWall(); state.On = true; state.Save(); break;
                    case "clearLog": log.Clear(); break;
                    case "reset": await Reset().ConfigureAwait(false); break;
                    case "inspect":
                        var (facts, kitTask) = OtherPrograms.Look(sid);
                        return JsonValue.Obj(("facts", ServiceProtocol.Pack(facts)), ("kitTask", kitTask));
                    case "fix": Fix(request, sid); break;
                    case "update": Update(request); break;
                    default: throw new CoreException(LF($"Not allowed: {op}"));
                }
                return JsonValue.Obj();
            }
            catch (WallException e) { log.Add($"[Bubble Zip] {e.Message}"); throw new CoreException(L("The wall did not load. Nothing is protected yet.") + $" ({e.Message})"); }
        });
    }

    JsonValue Status()
    {
        var holds = Wall.Holds();
        return JsonValue.Obj(
            ("version", UpdateChecker.CurrentVersion), ("installed", state.Installed), ("on", state.On),
            ("running", engines.IsRunning), ("tunnel", engines.TunnelUp), ("wall", holds), ("logSize", log.Size));
    }

    // MARK: on, off, new settings

    void RaiseWall()
    {
        Files.RefreshEngines();
        Wall.Raise(Files.SingBox, Saved() is { } config ? Trouble.Servers(config, Names.Known()) : []);
        if (!Wall.Holds()) throw new CoreException(L("The wall did not load. Nothing is protected yet."));
    }

    /// <summary>The wall first, then the addresses of the servers, then the engines.</summary>
    async Task Run(ServiceConfig config)
    {
        RaiseWall();
        var (names, all) = await Names.Find(config).ConfigureAwait(false);
        if (names.Count > 0) RaiseWall(); // with their addresses
        if (!all) log.Add("[Bubble Zip] some servers have no address yet: the network or their names do not answer");
        (pinned, allNamed) = (names, all);
        engines.Start(Names.Pin(config, names));
    }

    Dictionary<string, string[]> pinned = [];
    volatile bool allNamed = true;

    /// <summary>A server may move to another address, and at the start of Windows there may be no network yet.</summary>
    async Task FollowNames()
    {
        while (true)
        {
            await Task.Delay(allNamed ? TimeSpan.FromMinutes(30) : TimeSpan.FromMinutes(1)).ConfigureAwait(false);
            try
            {
                await turn.Take(false, async () =>
                {
                    if (!state.On || !engines.IsRunning || Saved() is not { } config) return true;
                    var (names, all) = await Names.Find(config).ConfigureAwait(false);
                    allNamed = all;
                    if (Names.Same(names, pinned) || turn.OffIsWaiting) return true;
                    log.Add("[Bubble Zip] a server has a new address, starting again");
                    await engines.Stop().ConfigureAwait(false);
                    await Run(config).ConfigureAwait(false);
                    return true;
                }).ConfigureAwait(false);
            }
            catch (Exception e) { log.Add($"[Bubble Zip] names: {e.Message}"); }
        }
    }

    async Task Start(JsonValue request, bool check)
    {
        Files.RefreshEngines();
        var (config, _) = await SaveConfig(request).ConfigureAwait(false);
        await engines.Stop().ConfigureAwait(false);
        await Trouble.CheckPorts(config).ConfigureAwait(false);
        log.Add(Trouble.Marker);
        RaiseWall();
        // From here on the wall stays, even if the proxy does not answer: opening the
        // internet would show the real address. The person decides in the app.
        state.Installed = state.On = true;
        state.Save();
        await Run(config).ConfigureAwait(false);
        var up = await WaitTunnel().ConfigureAwait(false);
        if (!check || turn.OffIsWaiting) return;
        if (!up) throw Failed(L("The tunnel did not come up. The wall is up and your real address is hidden."), config);
        if (!await HasInternet().ConfigureAwait(false) && !turn.OffIsWaiting)
            throw Failed(L("There is no internet through the proxy or VPN. The wall is up and your real address is hidden."), config);
    }

    CoreException Failed(string what, ServiceConfig config)
    {
        var why = Trouble.Explain(log.Tail(400), config);
        if (why.Length == 0) return new(what);
        foreach (var line in why.Split('\n')) log.Add($"[Bubble Zip] {line}");
        return new(what + "\n" + L("What happened:") + " " + why);
    }

    async Task Apply(JsonValue request)
    {
        var (config, restart) = await SaveConfig(request).ConfigureAwait(false);
        if (!state.On || !restart) return;
        await engines.Stop().ConfigureAwait(false);
        await Run(config).ConfigureAwait(false);
        await WaitTunnel().ConfigureAwait(false);
    }

    async Task TurnOff()
    {
        state.On = false; // stays off after a restart too
        state.Save();
        await engines.Stop().ConfigureAwait(false);
        Wall.Remove();
    }

    /// <summary>Settings → Remove: puts back what was changed and forgets the passwords.</summary>
    async Task Reset()
    {
        await TurnOff().ConfigureAwait(false);
        OtherPrograms.Restore(state.Changes);
        state.Changes = [];
        state.Installed = false;
        state.Save();
        File.Delete(Files.Config);
        Names.Forget();
        log.Clear();
    }

    public async Task Uninstall() => await turn.Take(true, async () =>
    {
        await Reset().ConfigureAwait(false);
        log.Close();
        return true;
    }).ConfigureAwait(false);

    async Task<bool> WaitTunnel()
    {
        for (var i = 0; i < 200 && !turn.OffIsWaiting; i++)
        {
            if (engines.TunnelUp) return true;
            await Task.Delay(100).ConfigureAwait(false);
        }
        return false;
    }

    /// <summary>Asks through the service's own local ports, whose only way out is the proxy or the VPN.
    /// A plain request could leave with the real address.</summary>
    async Task<bool> HasInternet()
    {
        for (var i = 0; i < 3; i++)
        {
            foreach (var port in new[] { KitExporter.ProbeProxyPort, KitExporter.ProbeVpnPort })
            {
                if (turn.OffIsWaiting) return false;
                try
                {
                    using var http = new HttpClient(new SocketsHttpHandler { Proxy = new WebProxy($"socks5://127.0.0.1:{port}") }) { Timeout = TimeSpan.FromSeconds(10) };
                    using var answer = await http.GetAsync("https://www.gstatic.com/generate_204").ConfigureAwait(false);
                    if (answer.StatusCode == HttpStatusCode.NoContent) return true;
                }
                catch (Exception e) when (e is HttpRequestException or TaskCanceledException) { }
            }
            await Task.Delay(2000).ConfigureAwait(false);
        }
        return false;
    }

    // MARK: config

    [GeneratedRegex(@"\A[a-z0-9][a-z0-9!@._-]*\.srs\z")] private static partial Regex RuleFile();

    /// <summary>Checks and saves a config with the rule databases that came with it. Restart is false when the
    /// running sing-box can go on: only the chosen VPN server differs, and the app switches that live.</summary>
    static async Task<(ServiceConfig Config, bool Restart)> SaveConfig(JsonValue request)
    {
        var config = ServiceConfig.Decode(Convert.FromBase64String(request["config"]?.Str ?? ""));
        ConfigGuard.Check(config);
        var databases = request["rules"];
        var sets = new List<JsonValue>();
        foreach (var set in config.SingBox["route"]?["rule_set"]?.Items ?? [])
        {
            if (set["path"]?.Str is not { } source) { sets.Add(set); continue; }
            var name = source[(source.LastIndexOfAny(['\\', '/']) + 1)..];
            if (!RuleFile().IsMatch(name) || databases?[name]?.Str is not { } bytes)
                throw new CoreException(LF($"rule database {name} is missing or has a bad name"));
            var target = Path.Combine(Files.Rules, name);
            AtomicFile.Write(target, Convert.FromBase64String(bytes));
            Files.LetEnginesRead(target);
            sets.Add(set.With("path", target));
        }
        var singBox = config.SingBox;
        if (sets.Count > 0) singBox = singBox.With("route", singBox["route"]!.With("rule_set", sets));
        if (config.Xray is { } xray && await Engines.Check(Files.Xray, ["run", "-test", "-config", "stdin:"], xray).ConfigureAwait(false) is { } no)
            throw new CoreException(LF($"Xray rejected the XHTTP servers: {no[^Math.Min(no.Length, 300)..]}"));
        if (await Engines.Check(Files.SingBox, ["check", "-c", "stdin"], singBox).ConfigureAwait(false) is { } refusal)
            throw new CoreException(LF($"sing-box rejected the config: {refusal[..Math.Min(refusal.Length, 400)]}"));

        var fresh = new ServiceConfig(singBox, config.Xray);
        var old = Saved();
        AtomicFile.Write(Files.Config, fresh.Encoded());
        return (fresh, old is null || old.Xray != fresh.Xray || !KitExporter.DiffersOnlyInServer(old.SingBox, singBox));
    }

    static ServiceConfig? Saved()
    {
        try { return ServiceConfig.Decode(File.ReadAllBytes(Files.Config)); }
        catch (Exception e) when (e is IOException or System.Text.Json.JsonException or CoreException) { return null; }
    }

    // MARK: other programs

    void Remember(Change change)
    {
        // The first value counts: later ones may already be ours.
        if (state.Changes.Any(c => (c.Kind, c.Where, c.Name) == (change.Kind, change.Where, change.Name))) return;
        state.Changes.Add(change);
        state.Save();
    }

    void Fix(JsonValue request, string? sid)
    {
        var name = request["name"]?.Str ?? "";
#if LINUX
        OtherPrograms.Person = sid;
#endif
        switch (request["what"]?.Str)
        {
            // Looked up again here: the service never takes a list of programs from outside.
            case "app": if (OtherPrograms.Look(sid).Facts.Programs.FirstOrDefault(p => p.Name == name) is { } program) OtherPrograms.TurnOff(program, Remember); break;
            case "singbox": OtherPrograms.KillSingBox(OtherPrograms.Look(sid).Facts.SingBoxPids); break;
            case "proxy": if (sid is not null) OtherPrograms.TurnOffProxy(sid, Remember); break;
            case "port": if (request["port"]?.Int is { } port) OtherPrograms.FreePort(port); break;
#if !LINUX
            case "kit": OtherPrograms.TakeOverKit(); break;
            case "firewall": OtherPrograms.CloseFirewall(); break;
            case "oldguard": OtherPrograms.RemoveOldGuard(); break;
#endif
        }
    }

    // MARK: update

    /// <summary>The installer is copied into the service's own folder first and checked there, so it cannot be
    /// swapped between the check and the start. It stops this service, replaces the files and starts it again.</summary>
#if LINUX
    /// <summary>On Linux the person installs the package: the app opens the page of the release.</summary>
    static void Update(JsonValue request) => throw new CoreException(LF($"Not allowed: {"update"}"));
#else
    void Update(JsonValue request)
    {
        string version = request["version"]?.Str ?? "", source = request["path"]?.Str ?? "";
        if (Directory.Exists(Files.Update)) Directory.Delete(Files.Update, true);
        Directory.CreateDirectory(Files.Update);
        var installer = Path.Combine(Files.Update, "update.exe");
        try
        {
            var info = new FileInfo(source);
            if (!info.Exists || info.LinkTarget is not null || source.StartsWith(@"\\", StringComparison.Ordinal) || info.Length is 0 or > 1 << 30)
                throw new CoreException(L("The downloaded update cannot be read."));
            File.Copy(source, installer);
            UpdateSignature.Verify(installer, version, request["signature"]?.Str ?? "", UpdateChecker.CurrentVersion);
        }
        catch { Directory.Delete(Files.Update, true); throw; }
        state.ReopenApp = true;
        state.Save();
        Process.Start(new ProcessStartInfo(installer, ["/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART"]) { UseShellExecute = false, CreateNoWindow = true })!.Dispose();
    }
#endif
}
