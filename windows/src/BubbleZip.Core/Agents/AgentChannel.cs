using System.IO.Pipes;
using System.Text;

namespace BubbleZip.Core;

/// <summary>
/// The local channel between the MCP bridge and the app: a named pipe that only programs of the same person can
/// open, one JSON object per line each way. The name holds the person's folder, so two people on one PC, and the
/// sandbox, do not meet.
/// </summary>
public static class AgentChannel
{
    const int Limit = 4_000_000;

    /// <summary>On Linux a socket in the data folder, as on the Mac: a name in /tmp would depend on TMPDIR, which agents change.</summary>
    public static string Name(string dataFolder) => Os.IsLinux ? Path.Combine(Path.GetFullPath(dataFolder), "agent.sock") : "BubbleZip.Agent." + Convert.ToHexStringLower(
        System.Security.Cryptography.SHA256.HashData(Encoding.UTF8.GetBytes(Path.GetFullPath(dataFolder).ToLowerInvariant())))[..16];

    public static async Task Serve(string name, Func<JsonValue, Task<JsonValue>> handler, CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            NamedPipeServerStream pipe;
            try
            {
                if (Os.IsLinux && !OperatingSystem.IsWindows())
                {
                    var folder = Path.GetDirectoryName(name)!;
                    Directory.CreateDirectory(folder);
                    File.SetUnixFileMode(folder, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
                }
                pipe = new(name, PipeDirection.InOut, NamedPipeServerStream.MaxAllowedServerInstances, PipeTransmissionMode.Byte,
                    PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                try { await Task.Delay(2000, ct).ConfigureAwait(false); } catch (OperationCanceledException) { return; }
                continue;
            }
            try { await pipe.WaitForConnectionAsync(ct).ConfigureAwait(false); }
            catch (Exception e) when (e is IOException or OperationCanceledException or UnauthorizedAccessException) { await pipe.DisposeAsync().ConfigureAwait(false); continue; }
            _ = Talk(pipe, handler, ct);
        }
    }

    static async Task Talk(NamedPipeServerStream pipe, Func<JsonValue, Task<JsonValue>> handler, CancellationToken ct)
    {
        await using var _ = pipe.ConfigureAwait(false);
        try
        {
            var reader = new LineReader(pipe);
            while (await reader.Read(ct).ConfigureAwait(false) is { } line)
            {
                var answer = JsonValue.TryParse(line) is { } request ? await handler(request).ConfigureAwait(false) : JsonValue.Obj(("ok", false), ("error", "Unknown method"));
                await WriteLine(pipe, answer, ct).ConfigureAwait(false);
            }
        }
        catch (Exception e) when (e is IOException or OperationCanceledException or InvalidDataException) { } // the other side may leave at any moment
    }

    internal static async Task WriteLine(Stream s, JsonValue v, CancellationToken ct = default)
    {
        await s.WriteAsync((byte[])[.. v.Encode(pretty: false), (byte)'\n'], ct).ConfigureAwait(false);
        await s.FlushAsync(ct).ConfigureAwait(false);
    }

    /// <summary>StreamReader would take a line of any length.</summary>
    internal sealed class LineReader(Stream s)
    {
        readonly byte[] chunk = new byte[64 * 1024];
        readonly List<byte> rest = [];

        public async Task<string?> Read(CancellationToken ct = default)
        {
            while (true)
            {
                if (rest.IndexOf((byte)'\n') is >= 0 and var end)
                {
                    var line = Encoding.UTF8.GetString([.. rest.Take(end)]);
                    rest.RemoveRange(0, end + 1);
                    return line;
                }
                if (rest.Count > Limit) throw new InvalidDataException("line too long");
                var n = await s.ReadAsync(chunk, ct).ConfigureAwait(false);
                if (n == 0) return null;
                rest.AddRange(chunk.AsSpan(0, n));
            }
        }
    }
}

/// <summary>The bridge's side. Connects again if the app was restarted.</summary>
public sealed class AgentClient(string name) : IDisposable
{
    NamedPipeClientStream? pipe;
    AgentChannel.LineReader? reader;

    public void Dispose() => pipe?.Dispose();

    public async Task<bool> Connect(int timeoutMs = 300)
    {
        if (pipe is { IsConnected: true }) return true;
        pipe?.Dispose();
        pipe = new(".", name, PipeDirection.InOut, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
        try { await pipe.ConnectAsync(timeoutMs).ConfigureAwait(false); }
        catch (Exception e) when (e is TimeoutException or IOException or UnauthorizedAccessException) { return false; }
        reader = new(pipe);
        return true;
    }

    public async Task<JsonValue> Send(JsonValue request)
    {
        for (var attempt = 0; attempt < 2; attempt++)
        {
            if (!await Connect().ConfigureAwait(false)) throw new CoreException("Bubble Zip is not running");
            try
            {
                await AgentChannel.WriteLine(pipe!, request).ConfigureAwait(false);
                if (await reader!.Read().ConfigureAwait(false) is { } line) return JsonValue.Parse(line);
            }
            catch (IOException) { }
            pipe!.Dispose();
            pipe = null;
        }
        throw new CoreException("Bubble Zip did not answer");
    }
}

/// <summary>The Model Context Protocol side of the bridge (JSON-RPC 2.0 over stdio). Tool definitions and the
/// guide are known here, so `initialize` and `tools/list` work even before the app answers; calls go to the app.</summary>
public sealed class McpServer(string version, Func<JsonValue, Task<JsonValue>> call)
{
    static readonly string[] Versions = ["2025-06-18", "2025-03-26", "2024-11-05"];

    /// <summary>The response line, or null for a notification.</summary>
    public async Task<string?> Handle(string line)
    {
        if (JsonValue.TryParse(line) is not { } message)
            return JsonValue.Obj(("jsonrpc", "2.0"), ("id", JsonValue.Null), ("error", JsonValue.Obj(("code", -32700), ("message", "Parse error")))).ToJson();
        if (message["method"]?.Str is not { } method || message["id"] is not { } id) return null;
        string Ok(JsonValue result) => JsonValue.Obj(("jsonrpc", "2.0"), ("id", id), ("result", result)).ToJson();
        static JsonValue Text(string text, bool isError, JsonValue? structured = null) => JsonValue.Obj(
            ("content", JsonValue.Arr(JsonValue.Obj(("type", "text"), ("text", text)))), ("isError", isError), ("structuredContent", structured));
        switch (method)
        {
            case "initialize":
                var asked = message["params"]?["protocolVersion"]?.Str;
                return Ok(JsonValue.Obj(
                    ("protocolVersion", Versions.Contains(asked) ? asked : Versions[0]), ("capabilities", JsonValue.Obj(("tools", JsonValue.Obj(("listChanged", false))))),
                    ("serverInfo", JsonValue.Obj(("name", "bubble-zip"), ("title", "Bubble Zip"), ("version", version))), ("instructions", AgentGuide.Instructions)));
            case "ping": return Ok(JsonValue.Obj());
            case "tools/list": return Ok(JsonValue.Obj(("tools", JsonValue.Arr(AgentTools.All.Select(t => t.McpDefinition)))));
            case "tools/call":
                try
                {
                    var answer = await call(JsonValue.Obj(("method", "call"), ("params", JsonValue.Obj(
                        ("name", message["params"]?["name"]?.Str ?? ""), ("arguments", message["params"]?["arguments"] ?? JsonValue.Obj()))))).ConfigureAwait(false);
                    if (answer["ok"]?.Bool != true) return Ok(Text(answer["error"]?.Str ?? "Error", true));
                    var result = answer["result"] ?? JsonValue.Obj();
                    return Ok(Text(result.ToJson(pretty: true), false, result.Kind == JsonKind.Object ? result : null));
                }
                catch (CoreException e) { return Ok(Text($"{e.Message}. Open Bubble Zip and make sure Settings → AI Agents → Allow AI agents is on.", true)); }
            default:
                return JsonValue.Obj(("jsonrpc", "2.0"), ("id", id), ("error", JsonValue.Obj(("code", -32601), ("message", $"Method not found: {method}")))).ToJson();
        }
    }
}
