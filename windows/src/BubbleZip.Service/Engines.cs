using System.Diagnostics;
using System.Net.NetworkInformation;
using System.Text;
using System.Text.RegularExpressions;
using BubbleZip.Core;

namespace BubbleZip.Service;

/// <summary>Keeps sing-box (and Xray, when a server needs it) running. When one stops by itself it is
/// started again; the wall stands meanwhile, so nothing goes around the tunnel.</summary>
sealed partial class Engines(LogFile log)
{
    readonly nint job = Native.CreateKillJob();
    readonly Lock gate = new();
    CancellationTokenSource? running;
    Task keeper = Task.CompletedTask;
    volatile Process? singBox;
    volatile string? tunnel;

    public bool IsRunning => singBox is { HasExited: false };
    /// <summary>The tunnel is up and the wall lets programs into it.</summary>
    public bool TunnelUp => IsRunning && tunnel is not null;

    public void Start(ServiceConfig config)
    {
        lock (gate)
        {
            running = new();
            var ct = running.Token;
            keeper = Task.WhenAll(
                Task.Run(() => Keep("sing-box", () => RunSingBox(config.SingBox, ct), ct)),
                config.Xray is { } xray ? Task.Run(() => Keep("xray", () => RunXray(xray, ct), ct)) : Task.CompletedTask);
        }
    }

    public async Task Stop()
    {
        CancellationTokenSource? old;
        lock (gate) { old = running; running = null; }
        if (old is null) return;
        old.Cancel();
        await keeper.ConfigureAwait(false);
        old.Dispose();
    }

    async Task Keep(string name, Func<Task> run, CancellationToken ct)
    {
        for (var failures = 0; !ct.IsCancellationRequested; failures++)
        {
            var since = Stopwatch.StartNew();
            try { await run().ConfigureAwait(false); }
            catch (Exception e) when (!ct.IsCancellationRequested) { log.Add($"[Bubble Zip] {name}: {e.Message}"); }
            catch (Exception) { return; }
            if (ct.IsCancellationRequested) return;
            if (since.Elapsed > TimeSpan.FromMinutes(1)) failures = 0;
            var wait = Math.Min(1 << Math.Min(failures, 4), 15);
            log.Add($"[Bubble Zip] {name} stopped, starting again in {wait} s");
            try { await Task.Delay(TimeSpan.FromSeconds(wait), ct).ConfigureAwait(false); } catch (OperationCanceledException) { return; }
        }
    }

    async Task RunSingBox(JsonValue config, CancellationToken ct)
    {
        // A name that was in use when sing-box died can stay taken until Windows restarts.
        var name = Native.TunnelPrefix + Convert.ToHexStringLower(Guid.NewGuid().ToByteArray()[..2]);
        var process = Launch(Files.SingBox, ["run", "-c", "stdin", "-D", Files.Work], WithTunnelName(config, name));
        singBox = process;
        try
        {
            var exited = process.WaitForExitAsync(ct);
            for (var i = 0; i < 300 && !exited.IsCompleted; i++)
            {
                if (IsUp(name) && Native.AdapterLuid(name) is { } luid)
                {
                    Wall.OpenTunnel(luid);
                    Native.TunnelIsUp(name);
                    tunnel = name;
                    log.Add($"[Bubble Zip] the tunnel is up ({name})");
                    break;
                }
                await Task.WhenAny(exited, Task.Delay(100, ct)).ConfigureAwait(false);
            }
            await exited.ConfigureAwait(false);
        }
        finally
        {
            tunnel = null;
            Close(process);
            singBox = null;
            try { Wall.CloseTunnel(); } catch (WallException e) { log.Add($"[Bubble Zip] {e.Message}"); }
        }
    }

    async Task RunXray(JsonValue config, CancellationToken ct)
    {
        var process = Launch(Files.Xray, ["run", "-config", "stdin:"], config);
        try { await process.WaitForExitAsync(ct).ConfigureAwait(false); }
        finally { Close(process); }
    }

    static bool IsUp(string name) => NetworkInterface.GetAllNetworkInterfaces().Any(n => n.Name == name && (n.OperationalStatus == OperationalStatus.Up || Os.IsLinux && n.OperationalStatus == OperationalStatus.Unknown));

    internal static JsonValue WithTunnelName(JsonValue config, string name) => config.With("inbounds",
        (config["inbounds"]?.Items ?? []).Select(i => i["type"]?.Str == "tun" ? i.With("interface_name", name) : i).ToArray());

    static void Close(Process p)
    {
        try { if (!p.HasExited) { p.Kill(); p.WaitForExit(5000); } } catch (InvalidOperationException) { }
        p.Dispose();
    }

    /// <summary>The config goes in through standard input: passwords are not on a command line or in one more file.</summary>
    Process Launch(string path, string[] arguments, JsonValue config)
    {
        (path, arguments) = Native.AsEngine(path, arguments);
        var p = new Process
        {
            StartInfo = new(path, arguments)
            {
                UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = Files.Work,
                RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8,
            },
        };
        p.OutputDataReceived += (_, e) => log.Add(e.Data);
        p.ErrorDataReceived += (_, e) => log.Add(e.Data);
        p.Start();
        Native.Assign(job, p);
        p.BeginOutputReadLine();
        p.BeginErrorReadLine();
        p.StandardInput.BaseStream.Write(config.Encode(pretty: false));
        p.StandardInput.Close();
        return p;
    }

    /// <summary>Asks the engine itself whether it accepts a config. Returns its words when it does not.</summary>
    public static async Task<string?> Check(string path, string[] arguments, JsonValue config)
    {
        (path, arguments) = Native.AsEngine(path, arguments);
        using var p = Process.Start(new ProcessStartInfo(path, arguments)
        {
            UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = Files.Work,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
        })!;
        Task<string> output = p.StandardOutput.ReadToEndAsync(), error = p.StandardError.ReadToEndAsync();
        try
        {
            await p.StandardInput.BaseStream.WriteAsync(config.Encode(pretty: false)).ConfigureAwait(false);
            p.StandardInput.Close();
        }
        catch (IOException) { } // it quit without reading
        await p.WaitForExitAsync().ConfigureAwait(false);
        if (p.ExitCode == 0) return null;
        var text = await error.ConfigureAwait(false);
        return Colors().Replace(string.IsNullOrWhiteSpace(text) ? await output.ConfigureAwait(false) : text, "").Trim();
    }

    [GeneratedRegex("\u001b\\[[0-9;]*m")] internal static partial Regex Colors();
}

/// <summary>The engines' log: emptied when it grows past the limit.</summary>
sealed class LogFile(string path)
{
    const long Limit = 20_000_000;
    readonly Lock gate = new();
    StreamWriter? writer;

    public void Add(string? line)
    {
        if (line is null) return;
        lock (gate)
        {
            try
            {
                writer ??= new(new FileStream(path, FileMode.Append, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete)) { AutoFlush = true };
                if (writer.BaseStream.Length > Limit) writer.BaseStream.SetLength(0);
                writer.WriteLine(Engines.Colors().Replace(line, ""));
            }
            catch (IOException) { } // a full disk must not stop the protection
        }
    }

    public void Clear() { lock (gate) { if (writer is not null) writer.BaseStream.SetLength(0); else if (File.Exists(path)) File.WriteAllText(path, ""); } }

    public void Close() { lock (gate) { writer?.Dispose(); writer = null; } }

    public long Size => File.Exists(path) ? new FileInfo(path).Length : 0;

    public string[] Tail(int lines)
    {
        lines = Math.Clamp(lines, 1, 2000);
        if (!File.Exists(path)) return [];
        using var f = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        f.Seek(-Math.Min(f.Length, lines * 400L), SeekOrigin.End);
        return new StreamReader(f).ReadToEnd().Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).TakeLast(lines).ToArray();
    }
}
