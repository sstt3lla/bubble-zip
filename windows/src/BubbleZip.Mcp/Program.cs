using System.Diagnostics;
using System.Text;
using BubbleZip.Core;

// bubblezip-mcp — the Bubble Zip MCP server for AI agents (stdio transport). The agent starts it; it forwards
// tool calls to the running app over a local pipe. The app decides what an agent may see and do and removes
// every secret before answering.
//
//   bubblezip-mcp [--sandbox] [--data <folder>]
//
// stdout carries only MCP messages; diagnostics go to stderr.

var sandbox = args.Contains("--sandbox");
var at = Array.IndexOf(args, "--data");
var folder = at >= 0 && at + 1 < args.Length ? args[at + 1] : sandbox ? DataStore.SandboxDirectory : DataStore.DefaultDirectory;
using var client = new AgentClient(AgentChannel.Name(folder));
var launched = false;

// Starts Bubble Zip in the background once if it is not running.
async Task EnsureApp()
{
    if (await client.Connect() || launched || sandbox) return;
    launched = true;
    var app = Path.Combine(AppContext.BaseDirectory, ServiceProtocol.AppFile);
    if (!File.Exists(app)) return;
    Console.Error.WriteLine("bubblezip-mcp: Bubble Zip is not running, starting it");
    Process.Start(new ProcessStartInfo(app, "--background") { UseShellExecute = true })?.Dispose();
    for (var i = 0; i < 40 && !await client.Connect(); i++) await Task.Delay(250);
}

var server = new McpServer(UpdateChecker.CurrentVersion, async request => { await EnsureApp(); return await client.Send(request); });
using var input = new StreamReader(Console.OpenStandardInput(), new UTF8Encoding(false));
using var output = new StreamWriter(Console.OpenStandardOutput(), new UTF8Encoding(false)) { AutoFlush = true, NewLine = "\n" };
while (await input.ReadLineAsync() is { } line)
{
    if (string.IsNullOrWhiteSpace(line)) continue;
    if (await server.Handle(line) is { } reply) await output.WriteLineAsync(reply);
}
