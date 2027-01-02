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
/// <summary>Those that close the network while Windows starts, before the service is there: a loopback and a block for each kind of address.</summary>
int BootFilters()
{
    var file = Path.GetTempFileName();
    Run("netsh", "wfp", "show", "filters", $"file={file}", "verbose=on");
    return File.ReadAllText(file).Split("<name>Bubble Zip: boot ").Length - 1;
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

var engine = new SystemEngine(() => "live-test", Path.Combine(folder, "engines"), null, Path.GetTempPath());

// Two halves of windows/installer/update.ps1: turns the protection on, and looks for a way around it while the installer works.
if (args is ["protect"])
{
    Report("internet, tied to the card, before", await Tcp(true) == "open" && await Dns(true) == "open");
    try { await engine.Install(config); } catch (CoreException e) { Report("turns on", false, e.Message); }
    var on = await engine.Snapshot();
    Report("wall and tunnel are up", on is { TurnedOn: true, WallUp: true, Running: true, TunnelUp: true }, on.ToString());
    return failures == 0 ? 0 : 1;
}
if (args is ["watch", var ready, var stop])
{
    var attempts = new List<Task<string>>();
    var (passes, noService, noEngine, noWall) = (0, 0, 0, 0);
    bool Runs(string name) { var found = Process.GetProcessesByName(name); foreach (var p in found) p.Dispose(); return found.Length > 0; }
    // The list of filters is slow to get, so it has a loop of its own.
    var walls = Task.Run(async () => { var n = 0; while (!File.Exists(stop)) { n++; if (Filters() == 0) noWall++; await Task.Delay(200); } return n; });
    File.WriteAllText(ready, "");
    for (var t = Stopwatch.StartNew(); !File.Exists(stop) && t.Elapsed.TotalSeconds < 180; await Task.Delay(100))
    {
        passes++;
        if (!Runs("BubbleZipService")) noService++;
        if (!Runs("sing-box")) noEngine++;
        attempts.Add(Tcp(true));
        attempts.Add(Dns(true));
    }
    var got = await Task.WhenAll(attempts);
    Report("nothing went around during the update", attempts.Count > 20 && !got.Contains("open"), string.Join(", ", got.GroupBy(g => g).Select(g => $"{g.Key} {g.Count()}")));
    Report("the service was away for a part of it, so the wall stood alone", noService > 0 && noEngine > 0, $"{noService} and without sing-box {noEngine} of {passes} looks");
    var looks = await walls;
    Report("the filters were there all the time", looks > 0 && noWall == 0, $"{looks} looks");
    var back = "";
    Report("sites open again through the tunnel", await Until(async () => (back = await Web()) == "open" && Runs("sing-box"), 60), back);
    Report("the card is still closed", await Tcp(true) != "open" && await Dns(true) != "open" && Filters() > 0);
    return failures == 0 ? 0 : 1;
}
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
    Report("the filters are in Windows", Filters() > 0 && BootFilters() == 4, $"{Filters()} and {BootFilters()} for the start of Windows");
    Console.WriteLine("== protection on");
    try { await engine.Install(config); Report("turns on", true); } catch (CoreException e) { Report("turns on", false, e.Message); }
    s = await engine.Snapshot();
    Report("wall and tunnel are up", s is { TurnedOn: true, WallUp: true, Running: true, TunnelUp: true }, s.ToString());
    var web = await Web();
    Report("sites open", web == "open", web);
    using (var held = new TcpClient()) // stays open while the engine is asked about it
    {
        await held.ConnectAsync("www.gstatic.com", 443);
        IReadOnlyList<LiveConnection> live = [];
        for (var i = 0; i < 20 && live.Count == 0; i++) { await Task.Delay(250); live = await engine.LiveConnections(); }
        Report("through the tunnel", live.Count > 0, $"{live.Count} connections");
    }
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

    Console.WriteLine("== a real proxy and an XHTTP server, by rules");
    {
        // Both stand on this PC. The wall knows sing-box by its path, so the proxy runs from the service's folder.
        var bin = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "BubbleZip", "service", "bin");
        var id = Guid.NewGuid().ToString();
        var password = Guid.NewGuid().ToString("N");
        var proxyFile = Path.Combine(other, "proxy.json");
        File.WriteAllBytes(proxyFile, JsonValue.Obj(
            ("log", JsonValue.Obj(("level", "error"))),
            ("dns", JsonValue.Obj(("servers", JsonValue.Arr(JsonValue.Obj(("type", "udp"), ("tag", "names"), ("server", "1.1.1.1"), ("detour", "out")))))),
            ("inbounds", JsonValue.Arr(JsonValue.Obj(("type", "socks"), ("listen", cardAddress.ToString()), ("listen_port", 18081),
                ("users", JsonValue.Arr(JsonValue.Obj(("username", "live"), ("password", password))))))),
            ("outbounds", JsonValue.Arr(JsonValue.Obj(("type", "direct"), ("tag", "out"), ("bind_interface", card.Name)))),
            ("route", JsonValue.Obj(("default_domain_resolver", "names")))).Encode());
        // The VPN server goes out by a way of its own: it must not die together with the proxy.
        var exitFile = Path.Combine(other, "exit.json");
        // The other kinds of VPN stand in the same program: Hysteria2 (UDP), Trojan, Shadowsocks and VMess.
        var pem = Run(Path.Combine(bin, "sing-box.exe"), "generate", "tls-keypair", "live.test").Text;
        var certificateAt = pem.IndexOf("-----BEGIN CERT", StringComparison.Ordinal);
        var tls = JsonValue.Obj(("enabled", true), ("certificate", JsonValue.Strings([pem[certificateAt..].Trim()])), ("key", JsonValue.Strings([pem[..certificateAt].Trim()])));
        JsonValue Kind(string type, int port, JsonValue user, bool secure) => JsonValue.Obj(("type", type), ("listen", cardAddress.ToString()), ("listen_port", port),
            ("users", JsonValue.Arr(user)), ("tls", secure ? tls : null));
        var exit = JsonValue.Parse(File.ReadAllText(proxyFile).Replace("18081", "18084"));
        File.WriteAllBytes(exitFile, exit.With("inbounds", JsonValue.Arr([.. exit["inbounds"]!.Items!,
            Kind("hysteria2", 18085, JsonValue.Obj(("password", password)), true), Kind("trojan", 18086, JsonValue.Obj(("password", password)), true),
            Kind("vmess", 18087, JsonValue.Obj(("uuid", id)), false),
            JsonValue.Obj(("type", "shadowsocks"), ("listen", cardAddress.ToString()), ("listen_port", 18088), ("method", "aes-256-gcm"), ("password", password))])).Encode());
        var vpnFile = Path.Combine(other, "vpn.json");
        // Xray refuses servers without encryption outside the local network, so XHTTP gets the one VLESS has of its own.
        var pair = System.Text.RegularExpressions.Regex.Matches(Run(Path.Combine(folder, "engines", "xray.exe"), "vlessenc").Text, "\"(decryption|encryption)\": \"([^\"]+)\"");
        var (closed, opened) = (pair[0].Groups[2].Value, pair[1].Groups[2].Value);
        JsonValue Vless(int port, JsonValue? stream) => JsonValue.Obj(("listen", cardAddress.ToString()), ("port", port), ("protocol", "vless"),
            ("settings", JsonValue.Obj(("clients", JsonValue.Arr(JsonValue.Obj(("id", id)))), ("decryption", stream is null ? "none" : closed))), ("streamSettings", stream));
        File.WriteAllBytes(vpnFile, JsonValue.Obj(
            ("log", JsonValue.Obj(("loglevel", "warning"))),
            ("inbounds", JsonValue.Arr(Vless(18082, JsonValue.Obj(("network", "xhttp"), ("xhttpSettings", JsonValue.Obj(("path", "/up"))))), Vless(18083, null))),
            ("outbounds", JsonValue.Arr(JsonValue.Obj(("protocol", "socks"), ("settings", JsonValue.Obj(("servers", JsonValue.Arr(JsonValue.Obj(
                ("address", cardAddress.ToString()), ("port", 18084), ("users", JsonValue.Arr(JsonValue.Obj(("user", "live"), ("pass", password))))))))))))).Encode());

        var near = new ProxyConnection { Name = "Near", Host = cardAddress.ToString(), Port = 18081, Username = "live" };
        secrets.Set(near.SecretKey, password);
        // By name, as subscriptions write them: such a name answers with the address inside it.
        var byName = $"{cardAddress.ToString().Replace('.', '-')}.sslip.io";
        var (servers, outbounds) = LinkParser.Servers([
            $"vless://{id}@{cardAddress}:18082?type=xhttp&encryption={opened}&security=none&path=%2Fup&mode=auto#XHTTP by address",
            $"vless://{id}@{byName}:18082?type=xhttp&encryption={opened}&security=none&path=%2Fup&mode=auto#XHTTP by name",
            $"vless://{id}@{byName}:18083?type=tcp&security=none#TCP by name",
            $"hy2://{password}@{cardAddress}:18085?sni=live.test&insecure=1#Hysteria2", $"hy2://{password}@{byName}:18085?sni=live.test&insecure=1#Hysteria2 by name",
            $"trojan://{password}@{cardAddress}:18086?sni=live.test&insecure=1#Trojan", $"vmess://{id}@{cardAddress}:18087?encryption=auto#VMess",
            $"ss://aes-256-gcm:{password}@{cardAddress}:18088#Shadowsocks"]);
        Report("the links are read", servers.Count == 8 && servers.All(x => x.IsSupported), string.Join(", ", servers.Select(x => x.UnsupportedReason ?? x.Id)));
        var vpn = new VpnSubscription { Name = "Near", Servers = servers };
        secrets.Set(vpn.OutboundsSecretKey, JsonValue.Obj(outbounds).ToJson());
        var both = new AppData { Proxies = [near], ActiveProxyId = near.Id, Subscriptions = [vpn], ActiveVpnId = vpn.Id, Mode = RoutingMode.Split };
        both.Routing.RuleSets =
        [
            new() { Name = "Mine", Rules = [new() { Name = "VPN", Kind = MatchKind.Website, Values = ["example.com"], Route = RouteTarget.Vpn }] },
            new() { Name = "Russia", Remote = new() { Tags = ["geosite-category-ru"], Route = RouteTarget.Direct } },
        ];
        // Three programs, each sent its own way on the Rules tab.
        var tools = new Dictionary<RouteTarget, string>();
        foreach (var route in new[] { RouteTarget.Proxy, RouteTarget.Vpn, RouteTarget.Direct })
        {
            tools[route] = Path.Combine(Directory.CreateTempSubdirectory($"bz-{route}-").FullName, "curl.exe");
            File.Copy(Path.Combine(Environment.SystemDirectory, "curl.exe"), tools[route]);
            both.Routing.RouteApps([new AppTarget(tools[route], $"App {route}")], route, "App routes");
        }
        string App(RouteTarget route, string url) => Run(tools[route], "-s", "-k", "-m", "8", "-o", "NUL", "-w", "%{http_code}", url).Text.Trim();
        var made = new KitExporter(both, secrets, "live-test").BuildService(RoutingMode.Split, Path.Combine(folder, "rules"));
        // One more server, never used: the wall must open its exact address and port and nothing next to it.
        made = made with { SingBox = made.SingBox.With("outbounds", (JsonValue[])[.. made.SingBox["outbounds"]!.Items!,
            JsonValue.Obj(("type", "socks"), ("tag", "far"), ("server", "9.9.9.9"), ("server_port", 443))]) };

        using var proxyServer = Process.Start(new ProcessStartInfo(Path.Combine(bin, "sing-box.exe"), ["run", "-c", proxyFile]) { UseShellExecute = false })!;
        using var exitServer = Process.Start(new ProcessStartInfo(Path.Combine(bin, "sing-box.exe"), ["run", "-c", exitFile]) { UseShellExecute = false })!;
        using var vpnServer = Process.Start(new ProcessStartInfo(Path.Combine(bin, "xray.exe"), ["run", "-config", vpnFile]) { UseShellExecute = false })!;
        try
        {
            await Task.Delay(1500);
            Report("the servers run", !proxyServer.HasExited && !vpnServer.HasExited && !exitServer.HasExited);
            var clock = Stopwatch.StartNew();
            try { await engine.Install(made.Encoded()); Report("turns on", true, $"{clock.Elapsed.TotalSeconds:0.0} s"); } catch (CoreException e) { Report("turns on", false, e.Message); }
            async Task<string> Open(string url, int? port = null)
            {
                using var http = new HttpClient(new SocketsHttpHandler { UseProxy = port is not null, Proxy = port is null ? null : new WebProxy($"socks5://127.0.0.1:{port}") }) { Timeout = TimeSpan.FromSeconds(12) };
                try { return $"{(int)(await http.GetAsync(url)).StatusCode}"; }
                catch (Exception e) when (e is HttpRequestException or TaskCanceledException) { return (e.InnerException ?? e).Message; }
            }
            const string page = "https://www.gstatic.com/generate_204";
            foreach (var (name, answer) in new[]
            {
                ("a site through the proxy", await Open(page)), ("the proxy itself", await Open(page, KitExporter.ProbeProxyPort)),
                ("the XHTTP server itself", await Open(page, KitExporter.ProbeVpnPort)), ("a site through the XHTTP server", await Open("https://example.com/")),
                ("a site directly", await Open("https://ya.ru/")),
            }) Report(name, answer.Length == 3, answer);
            foreach (var server in servers)
            {
                await engine.BeginServerProbe(server.Id);
                var answer = await Open(page, KitExporter.CheckPort);
                Report($"VPN: {server.Name}", answer.Length == 3, answer);
            }
            Report("the exact address of a server is open", await Tcp(true, "9.9.9.9") == "open");
            var next = await Tcp(true, "9.9.9.9", 853);
            Report("another port of it is closed", next != "open", next);
            Report("other addresses are closed", await Tcp(true) != "open");

            // Some PCs do not recognise sing-box by its path. Here that permission is taken away for a while.
            Console.WriteLine("== Windows does not recognise sing-box");
            var gone4 = Wfp.Delete("Bubble Zip: sing-box", Run);
            Report("the permission is gone", gone4 == 4, $"{gone4}");
            var blind = await Tcp(true, "9.9.9.9");
            Report("a server is open by its address", blind == "open", blind);
            // The stand-in proxy lost its own way out too, except to that one open address.
            foreach (var server in servers)
            {
                await engine.BeginServerProbe(server.Id);
                var answer = await Open("https://9.9.9.9/", KitExporter.CheckPort);
                Report($"VPN: {server.Name}", answer.Length == 3, answer);
            }
            await engine.RepairLeakProtection();
            var back = await Open(page);
            Report("the wall is whole again", back.Length == 3, back);

            Console.WriteLine("== every app goes its own way");
            foreach (var route in tools.Keys) { var code = App(route, page); Report($"{route}", code == "204", code); }
            proxyServer.Kill();
            await Task.Delay(500);
            // By address: names are looked up through the proxy.
            foreach (var (route, opens) in new[] { (RouteTarget.Proxy, false), (RouteTarget.Vpn, true), (RouteTarget.Direct, true) })
            {
                var code = App(route, "https://1.1.1.1/");
                Report($"the proxy is gone, {route} {(opens ? "works" : "is closed")}", code != "000" == opens, code);
            }
            // All of them: with one server alive Auto rightly moves to it.
            vpnServer.Kill();
            exitServer.Kill();
            await Task.Delay(500);
            foreach (var (route, opens) in new[] { (RouteTarget.Vpn, false), (RouteTarget.Direct, true) })
            {
                var code = App(route, "https://1.1.1.1/");
                Report($"the VPN is gone, {route} {(opens ? "works" : "is closed")}", code != "000" == opens, code);
            }

            Console.WriteLine("== the proxy is dead");
            clock.Restart();
            try { await engine.Install(made.Encoded()); Report("says so", false); }
            catch (CoreException e) { Report("says so", e.Message.Contains("What happened") && !e.Message.Contains(cardAddress.ToString()), $"{clock.Elapsed.TotalSeconds:0.0} s: {e.Message}"); }
            Report("nothing goes around", await Tcp(true) != "open");

            Console.WriteLine("== a port is taken");
            await engine.Stop();
            using (var taken = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp))
            {
                taken.Bind(new IPEndPoint(IPAddress.Loopback, KitExporter.ProbeProxyPort));
                taken.Listen();
                try { await engine.Install(made.Encoded()); Report("says so", false); }
                catch (CoreException e) { Report("says so", e.Message.Contains($"{KitExporter.ProbeProxyPort}"), e.Message); }
            }
            Report("the internet stays open", Filters() == 0 && await Tcp(true) == "open");
        }
        finally
        {
            foreach (var p in new[] { proxyServer, vpnServer, exitServer }) if (!p.HasExited) p.Kill();
            await engine.Stop();
        }
    }

    Console.WriteLine("== the guard of the first scripts");
    // The same task and rules the scripts made, with an address nobody uses.
    var made1 = Run("powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
        "$ErrorActionPreference='Stop';" +
        "foreach ($g in 'ClaudeBubble','ClaudeBubbleChildren') { New-NetFirewallRule -Group $g -DisplayName \"$g test\" -Direction Outbound -Action Block -RemoteAddress 192.0.2.1 | Out-Null };" +
        "Register-ScheduledTask -TaskName ClaudeBubbleWall -Trigger (New-ScheduledTaskTrigger -AtStartup) -Action (New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-Command Start-Sleep 600') | Out-Null;" +
        "Start-ScheduledTask ClaudeBubbleWall");
    string Guard() => Run("powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
        "\"$(@(Get-NetFirewallRule -Group ClaudeBubble,ClaudeBubbleChildren -EA SilentlyContinue).Count) $((Get-ScheduledTask ClaudeBubbleWall).State)\"").Text.Trim();
    Report("made", made1.Code == 0 && Guard().StartsWith("2 "), made1.Text.Trim() + Guard());
    var guard = (await engine.InspectCompatibility()).FirstOrDefault(f => f.Kind is FindingKind.OldGuard);
    Report("found", guard is not null);
    if (guard is not null) await engine.Fix(guard);
    Report("removed", Guard() == "0 Disabled", Guard());
    Report("not found again", (await engine.InspectCompatibility()).All(f => f.Kind is not FindingKind.OldGuard));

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

/// <summary>Takes single filters of the wall away, to play a PC on which they do not work.</summary>
static class Wfp
{
    [System.Runtime.InteropServices.DllImport("fwpuclnt.dll")] static extern uint FwpmEngineOpen0(nint server, uint service, nint identity, nint session, out nint engine);
    [System.Runtime.InteropServices.DllImport("fwpuclnt.dll")] static extern uint FwpmEngineClose0(nint engine);
    [System.Runtime.InteropServices.DllImport("fwpuclnt.dll")] static extern uint FwpmFilterDeleteByKey0(nint engine, in Guid key);

    public static int Delete(string name, Func<string, string[], (int, string)> run)
    {
        var file = Path.GetTempFileName();
        run("netsh", ["wfp", "show", "filters", $"file={file}", "verbose=on"]);
        var keys = System.Xml.Linq.XDocument.Load(file).Descendants("item").Where(i => i.Element("displayData")?.Element("name")?.Value == name)
            .Select(i => Guid.Parse(i.Element("filterKey")!.Value)).ToList();
        File.Delete(file);
        if (FwpmEngineOpen0(0, 10, 0, 0, out var engine) != 0) return -1;
        try { return keys.Count(k => FwpmFilterDeleteByKey0(engine, k) == 0); } finally { FwpmEngineClose0(engine); }
    }
}
