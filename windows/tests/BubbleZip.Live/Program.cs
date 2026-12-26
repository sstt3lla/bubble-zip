using System.Diagnostics;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;
using BubbleZip.Core;

// Checks the service and the wall on a real Windows. It changes the network of the PC it runs on,
// so it runs on a GitHub machine only (.github/workflows/windows-live.yml), never on somebody's own PC.
if (Environment.GetEnvironmentVariable("GITHUB_ACTIONS") != "true") { Console.Error.WriteLine("For GitHub Actions only."); return 2; }

if (args is ["ping-service"]) // run from another folder: the service must not answer
{
    try { await ServiceClient.Call("status"); return 0; } catch (CoreException) { return 3; }
}

var failures = 0;
void Report(string what, bool ok, string? detail = null)
{
    if (!ok) failures++;
    Console.WriteLine($"{(ok ? "ok  " : "FAIL")}  {what}{(detail is null ? "" : $"  [{detail}]")}");
}

var folder = AppContext.BaseDirectory;
var card = NetworkInterface.GetAllNetworkInterfaces().First(n => n.OperationalStatus == OperationalStatus.Up
    && n.GetIPProperties().GatewayAddresses.Any(g => g.Address.AddressFamily == AddressFamily.InterNetwork && !g.Address.Equals(IPAddress.Any)));
var cardAddress = card.GetIPProperties().UnicastAddresses.First(a => a.Address.AddressFamily == AddressFamily.InterNetwork).Address;
var cardIndex = card.GetIPProperties().GetIPv4Properties().Index;

// A program that ties itself to the network card on purpose, to go around the tunnel.
Socket Tied(SocketType type, ProtocolType protocol)
{
    var s = new Socket(AddressFamily.InterNetwork, type, protocol);
    s.Bind(new IPEndPoint(cardAddress, 0));
    s.SetSocketOption(SocketOptionLevel.IP, (SocketOptionName)31 /* IP_UNICAST_IF */, IPAddress.HostToNetworkOrder(cardIndex));
    return s;
}
async Task<string> Tcp(bool tied, string host = "1.1.1.1", int port = 443)
{
    using var s = tied ? Tied(SocketType.Stream, ProtocolType.Tcp) : new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp);
    using var limit = new CancellationTokenSource(4000);
    try { await s.ConnectAsync(IPAddress.Parse(host), port, limit.Token); return "open"; }
    catch (OperationCanceledException) { return "timeout"; }
    catch (SocketException e) { return e.SocketErrorCode.ToString(); }
}
async Task<string> Dns(bool tied, string server = "8.8.8.8")
{
    using var s = tied ? Tied(SocketType.Dgram, ProtocolType.Udp) : new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
    using var limit = new CancellationTokenSource(4000);
    byte[] ask = [0x12, 0x34, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 7, .. "example"u8, 3, .. "com"u8, 0, 0, 1, 0, 1];
    try
    {
        await s.SendToAsync(ask, new IPEndPoint(IPAddress.Parse(server), 53), limit.Token);
        return await s.ReceiveAsync(new byte[1500], limit.Token) > 0 ? "open" : "empty";
    }
    catch (OperationCanceledException) { return "timeout"; }
    catch (SocketException e) { return e.SocketErrorCode.ToString(); }
}
async Task<string> Web()
{
    using var http = new HttpClient(new SocketsHttpHandler { UseProxy = false }) { Timeout = TimeSpan.FromSeconds(12) };
    try { return (await http.GetAsync("https://www.gstatic.com/generate_204")).StatusCode == HttpStatusCode.NoContent ? "open" : "answer"; }
    catch (Exception e) when (e is HttpRequestException or TaskCanceledException) { return (e.InnerException ?? e).GetType().Name; }
}
(int Code, string Text) Run(string file, params string[] a)
{
    using var p = Process.Start(new ProcessStartInfo(file, a) { RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false })!;
    var error = p.StandardError.ReadToEndAsync();
    var text = p.StandardOutput.ReadToEnd();
    p.WaitForExit();
    return (p.ExitCode, text + error.Result);
}
int Filters()
{
    var file = Path.GetTempFileName();
    Run("netsh", "wfp", "show", "filters", $"file={file}", "verbose=on");
    var count = File.ReadAllText(file).Split("Bubble Zip: ").Length - 1;
    File.Delete(file);
    return count;
}
int BootFilters()
{
    var file = Path.GetTempFileName();
    Run("netsh", "wfp", "show", "boottimepolicy", $"file={file}");
    var count = File.ReadAllText(file).Split("Bubble Zip: ").Length - 1;
    File.Delete(file);
    return count;
}
async Task<bool> Until(Func<Task<bool>> what, int seconds)
{
    for (var t = Stopwatch.StartNew(); t.Elapsed.TotalSeconds < seconds; await Task.Delay(200)) if (await what()) return true;
    return false;
}
int[] Engines() => Process.GetProcessesByName("sing-box").Select(p => { using (p) return p.Id; }).ToArray();
void Kill(string name) { foreach (var p in Process.GetProcessesByName(name)) using (p) p.Kill(); }

// The app's real config. The proxy itself is a stand-in: sing-box goes out by itself, as it does to a real one.
var secrets = new MemorySecretStore();
var proxy = new ProxyConnection { Name = "Test", Host = "192.0.2.1", Port = 1080 };
var data = new AppData { Proxies = [proxy], ActiveProxyId = proxy.Id, Mode = RoutingMode.Proxy };
var real = new KitExporter(data, secrets, "live-test").BuildService(RoutingMode.Proxy, Path.Combine(folder, "rules")).SingBox;
JsonValue Exit(JsonValue o) => o["tag"]?.Str != KitExporter.ProxyTag ? o
    : JsonValue.Obj(("type", "direct"), ("tag", KitExporter.ProxyTag), ("connect_timeout", "5s"));
var config = new ServiceConfig(real.With("outbounds", real["outbounds"]!.Items!.Select(Exit).ToArray())).Encoded();

var engine = new SystemEngine("live-test", Path.Combine(folder, "engines"), null, Path.GetTempPath());
try
{
    Console.WriteLine("== before");
    var s = await engine.Snapshot();
    Report("the service answers", s.ServiceReady, ServiceClient.LastError);
    Report("nothing is on", s is { TurnedOn: false, WallUp: false, Running: false } && Filters() == 0);
    Report("internet, tied to the card", await Tcp(true) == "open");
    Report("DNS, tied to the card", await Dns(true) == "open");
    var other = Directory.CreateTempSubdirectory("bz-other-").FullName;
    foreach (var f in Directory.GetFiles(folder)) File.Copy(f, Path.Combine(other, Path.GetFileName(f)));
    Report("the service ignores a copy of the app from another folder", Run(Path.Combine(other, "BubbleZip.exe"), "ping-service").Code == 3);
    var found = await engine.InspectCompatibility();
    Report("looks for other VPNs", true, string.Join("; ", found.Select(f => f.Title)));

    Console.WriteLine("== a config that tries to write a file");
    try { await engine.Start(new ServiceConfig(real.With("log", JsonValue.Obj(("output", @"C:\evil.txt")))).Encoded()); Report("is refused", false); }
    catch (CoreException e) { Report("is refused", !File.Exists(@"C:\evil.txt"), e.Message); }

    Console.WriteLine("== the wall alone");
    await engine.RaiseWall();
    Report("internet is closed", await Tcp(false) != "open", await Tcp(false));
    Report("DNS is closed", await Dns(false) != "open", await Dns(false));
    Report("the filters are in Windows", Filters() > 0, $"{Filters()} and {BootFilters()} for the start of Windows");

    foreach (var show in new[] { "filters", "boottimepolicy" })
    {
        var file = Path.GetTempFileName();
        Console.WriteLine($"-- {show}: {Run("netsh", "wfp", "show", show, $"file={file}").Text.Trim()}");
        var names = System.Text.RegularExpressions.Regex.Matches(File.ReadAllText(file), @"<name>(Bubble Zip: [^<]*)</name>(?s:.{0,400}?)<flags(?s:(.{0,200}?))</flags>|<flags/>");
        Console.WriteLine(string.Join('\n', names.Where(m => m.Groups[1].Success).GroupBy(m => m.Groups[1].Value + " " + System.Text.RegularExpressions.Regex.Replace(m.Groups[2].Value, @"\s+|<[^>]*>|numItems", " ")).Select(g => $"--   {g.Count()} x {g.Key}")));
        Console.WriteLine($"--   file {new FileInfo(file).Length} bytes, boot flags {File.ReadAllText(file).Split("FWPM_FILTER_FLAG_BOOTTIME").Length - 1}");
    }

    Console.WriteLine("== protection on");
    try { await engine.Install(config); Report("turns on", true); } catch (CoreException e) { Report("turns on", false, e.Message); }
    s = await engine.Snapshot();
    Report("wall and tunnel are up", s is { TurnedOn: true, WallUp: true, Running: true, TunnelUp: true }, s.ToString());
    var web = await Web();
    Report("sites open", web == "open", web);
    var live = await engine.LiveConnections();
    Report("through the tunnel", live.Count > 0, $"{live.Count} connections");
    foreach (var (name, attempt) in new (string, Func<Task<string>>)[]
    {
        ("TCP tied to the card is closed", () => Tcp(true)),
        ("DNS tied to the card is closed", () => Dns(true)),
        ("the router's DNS tied to the card is closed", () => Dns(true, card.GetIPProperties().GatewayAddresses.First(g => g.Address.AddressFamily == AddressFamily.InterNetwork).Address.ToString())),
    }) { var got = await attempt(); Report(name, got != "open", got); }
    Report("ping tied to the card is closed", Run("ping", "-n", "1", "-w", "3000", "-S", cardAddress.ToString(), "1.1.1.1").Code != 0);

    // Another copy of sing-box, started by hand, has no right to go out.
    var own = JsonValue.Obj(("log", JsonValue.Obj(("level", "error"))),
        ("inbounds", JsonValue.Arr(JsonValue.Obj(("type", "mixed"), ("listen", "127.0.0.1"), ("listen_port", 18080)))),
        ("outbounds", JsonValue.Arr(JsonValue.Obj(("type", "direct"), ("bind_interface", card.Name)))));
    var ownFile = Path.Combine(other, "own.json");
    File.WriteAllBytes(ownFile, own.Encode());
    using (var p = Process.Start(new ProcessStartInfo(Path.Combine(folder, "engines", "sing-box.exe"), ["run", "-c", ownFile]) { UseShellExecute = false })!)
    {
        await Task.Delay(2000);
        using var http = new HttpClient(new SocketsHttpHandler { Proxy = new WebProxy("socks5://127.0.0.1:18080") }) { Timeout = TimeSpan.FromSeconds(6) };
        var got = "open";
        try { await http.GetAsync("http://1.1.1.1/"); } catch (Exception e) when (e is HttpRequestException or TaskCanceledException) { got = "closed"; }
        Report("another copy of sing-box is closed", got == "closed" && !p.HasExited, p.HasExited ? "it did not start" : got);
        if (!p.HasExited) p.Kill();
    }

    Console.WriteLine("== sing-box is killed");
    var before = Engines();
    Kill("sing-box");
    var leaks = new List<string>();
    for (var i = 0; i < 5; i++) leaks.Add(await Tcp(true));
    Report("nothing goes around", !leaks.Contains("open"), string.Join(", ", leaks));
    Report("it comes back by itself", await Until(async () => (await engine.Snapshot()).TunnelUp && !Engines().Intersect(before).Any(), 40));
    Report("sites open again", await Until(async () => await Web() == "open", 20));

    Console.WriteLine("== the service is killed");
    Kill("BubbleZipService");
    leaks = [await Tcp(true), await Tcp(true)];
    Report("nothing goes around", !leaks.Contains("open"), string.Join(", ", leaks));
    Report("Windows starts it again and the tunnel is back", await Until(async () => (await engine.Snapshot()).TunnelUp, 60));
    Report("sites open again", await Until(async () => await Web() == "open", 20));

    Console.WriteLine("== off");
    await engine.Stop();
    s = await engine.Snapshot();
    Report("everything is off", s is { TurnedOn: false, WallUp: false, Running: false } && Engines().Length == 0, s.ToString());
    Report("no filters are left", Filters() == 0 && BootFilters() == 0);
    Report("internet, tied to the card", await Tcp(true) == "open");

    Console.WriteLine("== emergency off, without the app");
    await engine.Start(config);
    var off = Run(Path.Combine(folder, "BubbleZipService.exe"), "off");
    Report("the wall is gone", off.Code == 0 && Filters() == 0 && BootFilters() == 0, off.Text.Trim());
    Report("internet, tied to the card", await Tcp(true) == "open");

    Console.WriteLine("== uninstall while on");
    Report("the service is back", await Until(async () => (await engine.Snapshot()).ServiceReady, 20));
    await engine.Start(config);
    var log = await engine.Log(60);
    var gone = Run(Path.Combine(folder, "BubbleZipService.exe"), "uninstall");
    Report("removed", gone.Code == 0 && Filters() == 0 && BootFilters() == 0 && Run("sc.exe", "query", "BubbleZip").Code != 0, gone.Text.Trim());
    Report("its folder is gone", !Directory.Exists(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "BubbleZip", "service")));
    Report("internet", await Tcp(true) == "open");
    Console.WriteLine("== log\n" + string.Join('\n', log));
}
catch (Exception e)
{
    Report("no surprises", false, e.ToString());
    try { Console.WriteLine("== log\n" + string.Join('\n', await engine.Log(80))); } catch (CoreException) { }
}
Console.WriteLine(failures == 0 ? "== all good" : $"== {failures} failed");
return failures == 0 ? 0 : 1;
