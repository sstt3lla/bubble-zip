using System.Diagnostics;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;
using BubbleZip.Core;

// Checks the service and the wall on a real Ubuntu, as `BubbleZip.Live` does on Windows. It changes the network of the
// PC it runs on, so it runs on a GitHub machine only (.github/workflows/linux.yml), never on somebody's own PC.
// It runs as an ordinary person from /opt/bubble-zip; what needs root goes through sudo.
if (Environment.GetEnvironmentVariable("GITHUB_ACTIONS") != "true") { Console.Error.WriteLine("For GitHub Actions only."); return 2; }

if (args is ["ping-service"]) // run from another folder: the service must not answer
{
    try { await ServiceClient.Call("status"); return 0; } catch (CoreException) { return 3; }
}

// With a real keyring: `secrets-write file`, then `secrets-read file` in a new process. `secrets-none file`: there is no keyring.
if (args is ["secrets-write" or "secrets-read" or "secrets-none", var secretsFile])
{
    try
    {
        var store = FileSecretStore.ForCurrentUser(secretsFile);
        if (args[0] == "secrets-read") return store.Get("proxy") == "made-up-for-the-check" ? 0 : 4;
        store.Set("proxy", "made-up-for-the-check");
        return args[0] == "secrets-write" && !File.ReadAllText(secretsFile).Contains("made-up") ? 0 : 5;
    }
    catch (CoreException e) { Console.WriteLine(e.Message); return args[0] == "secrets-none" && !File.Exists(secretsFile) ? 0 : 6; }
}

var failures = 0;
void Report(string what, bool ok, string? detail = null)
{
    if (!ok) failures++;
    Console.WriteLine($"{(ok ? "ok  " : "FAIL")}  {what}{(detail is null ? "" : $"  [{detail.Trim()}]")}");
}

var folder = AppContext.BaseDirectory;
var card = NetworkInterface.GetAllNetworkInterfaces().First(n => n.OperationalStatus == OperationalStatus.Up
    && n.GetIPProperties().GatewayAddresses.Any(g => g.Address.AddressFamily == AddressFamily.InterNetwork && !g.Address.Equals(IPAddress.Any)));

// A program that ties itself to the network card on purpose, to go around the tunnel.
Socket Tied(SocketType type, ProtocolType protocol)
{
    var s = new Socket(AddressFamily.InterNetwork, type, protocol);
    s.SetRawSocketOption(1 /* SOL_SOCKET */, 25 /* SO_BINDTODEVICE */, Encoding.ASCII.GetBytes(card.Name + "\0"));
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
async Task<string> Open(string url, int? port = null)
{
    using var http = new HttpClient(new SocketsHttpHandler { UseProxy = port is not null, Proxy = port is null ? null : new WebProxy($"socks5://127.0.0.1:{port}") }) { Timeout = TimeSpan.FromSeconds(12) };
    try { return $"{(int)(await http.GetAsync(url)).StatusCode}"; }
    catch (Exception e) when (e is HttpRequestException or TaskCanceledException) { return (e.InnerException ?? e).Message; }
}
const string page = "https://www.gstatic.com/generate_204";
(int Code, string Text) Run(string file, params string[] a)
{
    using var p = Process.Start(new ProcessStartInfo(file, a) { RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false })!;
    var error = p.StandardError.ReadToEndAsync();
    var text = p.StandardOutput.ReadToEnd();
    p.WaitForExit();
    return (p.ExitCode, text + error.Result);
}
(int Code, string Text) Root(string command) => Run("sudo", "sh", "-c", command);
string WallText() => Root("nft list table inet bubblezip").Text;
bool HasWall() => Root("nft list table inet bubblezip").Code == 0;
bool AtBoot() => Root("test -s /var/lib/bubblezip/wall.nft").Code == 0;
async Task<bool> Until(Func<Task<bool>> what, int seconds)
{
    for (var t = Stopwatch.StartNew(); t.Elapsed.TotalSeconds < seconds; await Task.Delay(200)) if (await what()) return true;
    return false;
}
string[] Engines() => Root("pgrep -u bubblezip -f engines/").Text.Split('\n', StringSplitOptions.RemoveEmptyEntries);

// Counts, apart from the wall, what leaves through the network card and is not of the engines. It must stay at zero while the wall stands.
void Meter() => Root($$"""
    nft delete table inet bzcheck 2>/dev/null
    nft -f - <<X
    table inet bzcheck {
      chain out {
        type filter hook postrouting priority 300;
        oifname != "{{card.Name}}" accept
        ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 224.0.0.0/4 } accept
        meta skuid $(id -u bubblezip) accept
        ct mark 0x425a5a50 accept
        udp dport 53 meta skuid 0 counter comment "service names"
        udp dport 53 meta skuid 0 accept
        icmpv6 type nd-router-solicit ip6 daddr ff02::2 counter comment "asks the local network for a router"
        ip6 daddr { fe80::/10, fc00::/7, ff00::/8 } counter comment "local IPv6"
        ip6 daddr { fe80::/10, fc00::/7, ff00::/8 } accept
        meta skuid >= 0 log prefix "bzleak " flags all counter comment "leaks"
      }
    }
    X
    """);
(long Count, string Text) Leaks()
{
    var text = Root("nft list table inet bzcheck").Text;
    return (Regex.Match(text, "counter packets (\\d+) bytes \\d+ comment \"leaks\"") is { Success: true } m ? long.Parse(m.Groups[1].Value) : -1, text);
}
void NoLeaks(string when) { var l = Leaks(); Report($"packets past the tunnel {when}: 0", l.Count == 0, l.Count == 0 ? Regex.Match(l.Text, "counter packets \\d+ bytes \\d+ comment \"asks[^\"]*\"").Value : l.Text + Root("dmesg | grep bzleak | tail -5").Text); }

// How long the system thinks over its own small questions. A PC without its own name in /etc/hosts waits for the router; a note, not a demand.
void Pace(string when)
{
    (double Seconds, string Text) Time(string file, params string[] a) { var t = Stopwatch.StartNew(); var r = Run(file, a); return (t.Elapsed.TotalSeconds, r.Text.Trim().Replace('\n', ' ')); }
    var (sudo, own, full) = (Time("sudo", "true"), Time("getent", "ahosts", Environment.MachineName), Time("hostname", "-f"));
    Console.WriteLine($"note  pace of the system {when}: " + FormattableString.Invariant($"sudo {sudo.Seconds:0.0} s; own name {own.Seconds:0.0} s: {own.Text}; hostname -f {full.Seconds:0.0} s: {full.Text}"));
}

// A home router answers names itself and may give the network a domain of its own (`lan`, `fritz.box`). resolved asks it for such
// names and the wall is in the way. It waits whether the wall is silent or refuses (run 53162409428), so this is measured, not demanded.
void Router()
{
    string Was(string what) => Root($"resolvectl {what} {card.Name}").Text.Split(':', 2)[^1].Trim() is { Length: > 0 } t ? t : "''";
    var (dns, domain) = (Was("dns"), Was("domain"));
    var gateway = card.GetIPProperties().GatewayAddresses.First(g => g.Address.AddressFamily == AddressFamily.InterNetwork).Address;
    string Ask(string name) { var t = Stopwatch.StartNew(); Run("timeout", "20", "getent", "ahosts", name); return FormattableString.Invariant($"{name} {t.Elapsed.TotalSeconds:0.0} s"); }
    Root($"resolvectl dns {card.Name} {gateway}; resolvectl domain {card.Name} corp.example; resolvectl flush-caches");
    Console.WriteLine($"note  known limit, names of the router's network: {Ask("nas.corp.example")}, {Ask("printer")}, {Ask("www.gstatic.com")}");
    Root($"resolvectl dns {card.Name} {dns}; resolvectl domain {card.Name} {domain}; resolvectl flush-caches");
}

var secrets = new MemorySecretStore();
var proxy = new ProxyConnection { Name = "Test", Host = "192.0.2.1", Port = 1080 };
var data = new AppData { Proxies = [proxy], ActiveProxyId = proxy.Id, Mode = RoutingMode.Proxy };
var real = new KitExporter(data, secrets, "live-test").BuildService(RoutingMode.Proxy, Path.Combine(folder, "rules")).SingBox;
// The app's real config. The proxy itself is a stand-in: sing-box goes out by itself, as it does to a real one.
JsonValue Exit(JsonValue o) => o["tag"]?.Str != KitExporter.ProxyTag ? o
    : JsonValue.Obj(("type", "direct"), ("tag", KitExporter.ProxyTag), ("connect_timeout", "5s"));
var config = new ServiceConfig(real.With("outbounds", real["outbounds"]!.Items!.Select(Exit).ToArray())).Encoded();

var engine = new SystemEngine(() => "live-test", Path.Combine(folder, "engines"), null, Path.GetTempPath());
var servers3 = new List<Process>();
try
{
    Console.WriteLine($"== before, on {System.Runtime.InteropServices.RuntimeInformation.OSDescription}, card {card.Name}");
    var s = await engine.Snapshot();
    Report("the service answers", s.ServiceReady, ServiceClient.LastError);
    Report("nothing is on", s is { TurnedOn: false, WallUp: false, Running: false } && !HasWall() && !AtBoot());
    Pace("before");
    Console.WriteLine(Root("grep hosts: /etc/nsswitch.conf; cat /etc/hosts; cat /etc/resolv.conf | grep -v '^#'").Text);
    Report("internet, tied to the card", await Tcp(true) == "open");
    Report("DNS, tied to the card", await Dns(true) == "open");
    var other = Directory.CreateTempSubdirectory("bz-other-").FullName;
    Root($"chmod 755 {other}");
    foreach (var f in Directory.GetFiles(folder)) File.Copy(f, Path.Combine(other, Path.GetFileName(f)));
    Report("the service ignores a copy of the app from another folder", Run(Path.Combine(other, "BubbleZip"), "ping-service").Code == 3);
    Report("the settings of the service are closed", Run("cat", "/var/lib/bubblezip/state.json").Code != 0 && Run("ls", "/var/lib/bubblezip").Code != 0);
    var found = await engine.InspectCompatibility();
    Report("looks for other VPNs", true, string.Join("; ", found.Select(f => f.Title)));

    Console.WriteLine("== another VPN is turned off; the removal of the package puts it back");
    {
        // Stand-ins with the names of real ones: a service that starts with the PC and a program that opens at login.
        Root("printf '[Service]\\nExecStart=/usr/bin/sleep 9999\\n[Install]\\nWantedBy=multi-user.target\\n' > /etc/systemd/system/nordvpnd.service; systemctl daemon-reload; systemctl enable --now nordvpnd.service");
        var autostart = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".config/autostart/hiddify.desktop");
        Directory.CreateDirectory(Path.GetDirectoryName(autostart)!);
        File.WriteAllText(autostart, "[Desktop Entry]\nType=Application\nName=Hiddify\nExec=env A=1 /opt/hiddify/hiddify --tray\n");
        var others = (await engine.InspectCompatibility()).Where(f => f.Title.Contains("NordVPN") || f.Title.Contains("Hiddify")).ToList();
        Report("both are found", others.Count == 2, string.Join("; ", others.Select(f => $"{f.Title}: {f.Message}")));
        foreach (var f in others) await engine.Fix(f);
        Report("the service is off", Root("systemctl is-active nordvpnd.service").Code != 0 && Root("systemctl is-enabled nordvpnd.service").Code != 0);
        Report("it does not open at login, and the file is still the person's", DesktopFile.Parse(File.ReadAllText(autostart)) is { Hidden: true } && Run("stat", "-c", "%U", autostart).Text.Trim() == Environment.UserName);
        Report("not found again", !(await engine.InspectCompatibility()).Any(f => f.Title.Contains("NordVPN") || f.Title.Contains("Hiddify")));
    }

    Console.WriteLine("== a config that tries to write a file");
    try { await engine.Start(new ServiceConfig(real.With("log", JsonValue.Obj(("output", "/tmp/evil.txt")))).Encoded()); Report("is refused", false); }
    catch (CoreException e) { Report("is refused", !File.Exists("/tmp/evil.txt"), e.Message); }

    Console.WriteLine("== the wall alone");
    await engine.RaiseWall();
    Meter();
    Pace("with the wall alone");
    Report("internet is closed", await Tcp(false) != "open", await Tcp(false));
    Report("DNS is closed", await Dns(false) != "open", await Dns(false));
    Report("DNS of the system is closed", Run("getent", "ahostsv4", $"{Guid.NewGuid():N}.sslip.io").Code != 0);
    Report("the wall is in the kernel and waits for the next start", HasWall() && AtBoot());
    Report("root does not get out either", Root("curl -s -m 4 -o /dev/null https://1.1.1.1/").Code != 0);
    NoLeaks("with the wall alone");

    Console.WriteLine("== protection on");
    try { await engine.Install(config); Report("turns on", true); } catch (CoreException e) { Report("turns on", false, e.Message); }
    s = await engine.Snapshot();
    Report("wall and tunnel are up", s is { TurnedOn: true, WallUp: true, Running: true, TunnelUp: true }, s.ToString());
    Meter();
    Router();
    Pace("with protection on");
    Console.WriteLine(Root("journalctl --no-pager -n 400 -o short-precise -t sudo -t systemd-resolved | tail -12; resolvectl status | head -40").Text);
    var web = await Open(page);
    Report("sites open", web == "204", web);
    Report("names of sites go into the tunnel", Root("resolvectl status").Text is var names && names.Contains("~."), Regex.Match(Run("resolvectl", "query", "example.com").Text, "link: \\S+").Value);
    Report("the engine is not root", Run("ps", "-C", "sing-box", "-o", "user=").Text.Trim() == "bubblezip", Run("ps", "-C", "sing-box", "-o", "user=,args=").Text);
    using (var held = new TcpClient()) // stays open while the engine is asked about it
    {
        await held.ConnectAsync("www.gstatic.com", 443);
        IReadOnlyList<LiveConnection> live = [];
        for (var i = 0; i < 20 && live.Count == 0; i++) { await Task.Delay(250); live = await engine.LiveConnections(); }
        Report("through the tunnel", live.Count > 0, $"{live.Count} connections");
    }
    Report("tied to the card: TCP is closed", await Tcp(true) != "open", await Tcp(true));
    Report("tied to the card: DNS is closed", await Dns(true) != "open", await Dns(true));
    Report("DNS of the router is closed", Root($"curl -s -m 4 --interface {card.Name} telnet://{card.GetIPProperties().GatewayAddresses.First().Address}:53 </dev/null").Code != 0);
    var docker = Run("docker", "run", "--rm", "--network", "bridge", "busybox", "nc", "-w", "4", "-z", "1.1.1.1", "443");
    Report("what containers do is known", true, $"exit {docker.Code} {docker.Text}");
    NoLeaks("with protection on");

    Console.WriteLine("== sing-box is killed");
    var before = Engines();
    Root("pkill -9 -x sing-box");
    var leaks = new List<string>();
    for (var i = 0; i < 5; i++) leaks.Add(await Tcp(true));
    Report("nothing goes around", !leaks.Contains("open"), string.Join(", ", leaks));
    Report("it comes back by itself", await Until(async () => (await engine.Snapshot()).TunnelUp && !Engines().Intersect(before).Any(), 40));
    Report("sites open again", await Until(async () => await Open(page) == "204", 20));
    NoLeaks("while sing-box was away");

    Console.WriteLine("== the service is killed");
    Root("pkill -9 -f '^/opt/bubble-zip/BubbleZipService'");
    leaks = [await Tcp(true), await Tcp(true)];
    Report("nothing goes around", !leaks.Contains("open"), string.Join(", ", leaks));
    Report("systemd starts it again and the tunnel is back", await Until(async () => (await engine.Snapshot()).TunnelUp, 60));
    Report("sites open again", await Until(async () => await Open(page) == "204", 20));
    NoLeaks("while the service was away");

    Console.WriteLine("== as at the start of the PC: only the unit of the wall");
    Root("systemctl stop bubblezip.service; nft delete table inet bubblezip; systemctl restart bubblezip-wall.service");
    Report("the wall stands without the service", HasWall() && await Tcp(true) != "open", Root("systemctl is-active bubblezip-wall.service").Text);
    Root("systemctl start bubblezip.service");
    Report("protection is back by itself", await Until(async () => (await engine.Snapshot()).TunnelUp, 60));

    Console.WriteLine("== another program empties the firewall");
    Root("nft delete table inet bubblezip");
    Report("the service puts the wall back by itself", await Until(() => Task.FromResult(HasWall()), 10));
    Report("sites still open", await Until(async () => await Open(page) == "204", 20));
    Root("nft flush ruleset");
    Report("and after nft flush ruleset", await Until(() => Task.FromResult(HasWall()), 10));
    await engine.RepairLeakProtection();
    Report("the button repairs too", (await engine.Snapshot()).WallUp && HasWall());

    Console.WriteLine("== off");
    await engine.Stop();
    s = await engine.Snapshot();
    Report("everything is off", s is { TurnedOn: false, WallUp: false, Running: false } && Engines().Length == 0, s.ToString());
    Report("nothing is left", !HasWall() && !AtBoot() && !Run("ip", "link").Text.Contains("bubblezip"));
    Report("no routing rules are left", Run("ip", "rule").Text.Split('\n', StringSplitOptions.RemoveEmptyEntries).Length == 3, Run("ip", "rule").Text.Replace('\n', ';'));
    Report("internet, tied to the card", await Tcp(true) == "open");
    Report("sites open directly", await Until(async () => await Open(page) == "204", 10));

    Console.WriteLine("== a real proxy and VPN servers, by rules");
    {
        // They stand in a network of their own behind a virtual cable, like another PC. The tunnel and the wall of this PC are told to let that PC out.
        const string there = "10.77.0.2";
        var made0 = Root($"""
            set -e
            ip netns add bz; ip link add bzlive type veth peer name inside netns bz
            ip addr add 10.77.0.1/24 dev bzlive; ip link set bzlive up
            ip -n bz addr add {there}/24 dev inside; ip -n bz link set inside up; ip -n bz link set lo up; ip -n bz route add default via 10.77.0.1
            sysctl -q -w net.ipv4.ip_forward=1
            iptables -t nat -A POSTROUTING -s 10.77.0.0/24 -o {card.Name} -j MASQUERADE
            iptables -I FORWARD -i bzlive -j ACCEPT; iptables -I FORWARD -o bzlive -j ACCEPT
            ip rule add iif bzlive lookup main pref 50
            ip rule add to 10.77.0.0/24 iif {card.Name} lookup main pref 51
            """);
        Report("the network of the servers is made", made0.Code == 0, made0.Text);
        void LetServersOut() => Root("nft insert rule inet bubblezip forward iifname bzlive accept; nft insert rule inet bubblezip forward oifname bzlive accept");

        var id = Guid.NewGuid().ToString();
        var password = Guid.NewGuid().ToString("N");
        var proxyFile = Path.Combine(other, "proxy.json");
        File.WriteAllBytes(proxyFile, JsonValue.Obj(
            ("log", JsonValue.Obj(("level", "error"))),
            ("dns", JsonValue.Obj(("servers", JsonValue.Arr(JsonValue.Obj(("type", "udp"), ("tag", "names"), ("server", "1.1.1.1"), ("detour", "out")))))),
            ("inbounds", JsonValue.Arr(JsonValue.Obj(("type", "socks"), ("listen", there), ("listen_port", 18081),
                ("users", JsonValue.Arr(JsonValue.Obj(("username", "live"), ("password", password))))))),
            ("outbounds", JsonValue.Arr(JsonValue.Obj(("type", "direct"), ("tag", "out"), ("bind_interface", "inside")))),
            ("route", JsonValue.Obj(("default_domain_resolver", "names")))).Encode());
        var exitFile = Path.Combine(other, "exit.json");
        var pem = Run(Path.Combine(folder, "engines", "sing-box"), "generate", "tls-keypair", "live.test").Text;
        var certificateAt = pem.IndexOf("-----BEGIN CERT", StringComparison.Ordinal);
        var tls = JsonValue.Obj(("enabled", true), ("certificate", JsonValue.Strings([pem[certificateAt..].Trim()])), ("key", JsonValue.Strings([pem[..certificateAt].Trim()])));
        JsonValue Kind(string type, int port, JsonValue user, bool secure) => JsonValue.Obj(("type", type), ("listen", there), ("listen_port", port),
            ("users", JsonValue.Arr(user)), ("tls", secure ? tls : null));
        var exit = JsonValue.Parse(File.ReadAllText(proxyFile).Replace("18081", "18084"));
        File.WriteAllBytes(exitFile, exit.With("inbounds", JsonValue.Arr([.. exit["inbounds"]!.Items!,
            Kind("hysteria2", 18085, JsonValue.Obj(("password", password)), true), Kind("trojan", 18086, JsonValue.Obj(("password", password)), true),
            Kind("vmess", 18087, JsonValue.Obj(("uuid", id)), false),
            JsonValue.Obj(("type", "shadowsocks"), ("listen", there), ("listen_port", 18088), ("method", "aes-256-gcm"), ("password", password))])).Encode());
        var vpnFile = Path.Combine(other, "vpn.json");
        var pair = Regex.Matches(Run(Path.Combine(folder, "engines", "xray"), "vlessenc").Text, "\"(decryption|encryption)\": \"([^\"]+)\"");
        var (closed, opened) = (pair[0].Groups[2].Value, pair[1].Groups[2].Value);
        JsonValue Vless(int port, JsonValue? stream) => JsonValue.Obj(("listen", there), ("port", port), ("protocol", "vless"),
            ("settings", JsonValue.Obj(("clients", JsonValue.Arr(JsonValue.Obj(("id", id)))), ("decryption", stream is null ? "none" : closed))), ("streamSettings", stream));
        File.WriteAllBytes(vpnFile, JsonValue.Obj(
            ("log", JsonValue.Obj(("loglevel", "warning"))),
            ("inbounds", JsonValue.Arr(Vless(18082, JsonValue.Obj(("network", "xhttp"), ("xhttpSettings", JsonValue.Obj(("path", "/up"))))), Vless(18083, null))),
            ("outbounds", JsonValue.Arr(JsonValue.Obj(("protocol", "socks"), ("settings", JsonValue.Obj(("servers", JsonValue.Arr(JsonValue.Obj(
                ("address", there), ("port", 18084), ("users", JsonValue.Arr(JsonValue.Obj(("user", "live"), ("pass", password))))))))))))).Encode());

        var near = new ProxyConnection { Name = "Near", Host = there, Port = 18081, Username = "live" };
        secrets.Set(near.SecretKey, password);
        // By name, as subscriptions write them: such a name answers with the address inside it.
        var byName = $"{there.Replace('.', '-')}.sslip.io";
        var (servers, outbounds) = LinkParser.Servers([
            $"vless://{id}@{there}:18082?type=xhttp&encryption={opened}&security=none&path=%2Fup&mode=auto#XHTTP by address",
            $"vless://{id}@{byName}:18082?type=xhttp&encryption={opened}&security=none&path=%2Fup&mode=auto#XHTTP by name",
            $"vless://{id}@{byName}:18083?type=tcp&security=none#TCP by name",
            $"hy2://{password}@{there}:18085?sni=live.test&insecure=1#Hysteria2", $"hy2://{password}@{byName}:18085?sni=live.test&insecure=1#Hysteria2 by name",
            $"trojan://{password}@{there}:18086?sni=live.test&insecure=1#Trojan", $"vmess://{id}@{there}:18087?encryption=auto#VMess",
            $"ss://aes-256-gcm:{password}@{there}:18088#Shadowsocks"]);
        Report("the links are read", servers.Count == 8 && servers.All(x => x.IsSupported));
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
            tools[route] = Path.Combine(Directory.CreateTempSubdirectory($"bz-{route}-").FullName, "curl");
            File.Copy("/usr/bin/curl", tools[route]);
            both.Routing.RouteApps([new AppTarget(tools[route], $"App {route}")], route, "App routes");
        }
        string App(RouteTarget route, string url) => Run(tools[route], "-s", "-k", "-m", "8", "-o", "/dev/null", "-w", "%{http_code}", url).Text.Trim();
        var made = new KitExporter(both, secrets, "live-test").BuildService(RoutingMode.Split, Path.Combine(folder, "rules"));
        // One more server, never used: the wall must open its exact address and port and nothing next to it.
        made = made with { SingBox = made.SingBox.With("outbounds", (JsonValue[])[.. made.SingBox["outbounds"]!.Items!,
            JsonValue.Obj(("type", "socks"), ("tag", "far"), ("server", "9.9.9.9"), ("server_port", 443))]) };

        Process Server(string program, params string[] a)
        {
            var p = Process.Start(new ProcessStartInfo("sudo", ["ip", "netns", "exec", "bz", Path.Combine(folder, "engines", program), .. a]) { UseShellExecute = false })!;
            servers3.Add(p);
            return p;
        }
        var all = new[] { Server("sing-box", "run", "-c", proxyFile), Server("sing-box", "run", "-c", exitFile), Server("xray", "run", "-config", vpnFile) };
        await Task.Delay(2000);
        Report("the servers run", all.All(p => !p.HasExited));
        var clock = Stopwatch.StartNew();
        // The way out of the servers goes through this PC, so it is opened in the wall as soon as the wall is there.
        using var opening = new CancellationTokenSource();
        var opener = Task.Run(async () =>
        {
            while (!opening.IsCancellationRequested) { if (HasWall() && !WallText().Contains("bzlive")) LetServersOut(); await Task.Delay(200); }
        });
        try { await engine.Install(made.Encoded()); Report("turns on", true, $"{clock.Elapsed.TotalSeconds:0.0} s"); } catch (CoreException e) { Report("turns on", false, e.Message); }
        await Task.Delay(500);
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

        Console.WriteLine("== every app goes its own way");
        foreach (var route in tools.Keys) { var code = App(route, page); Report($"{route}", code == "204", code); }
        Root("pkill -9 -f 'sing-box run -c .*proxy.json'");
        await Task.Delay(500);
        foreach (var (route, opens) in new[] { (RouteTarget.Proxy, false), (RouteTarget.Vpn, true), (RouteTarget.Direct, true) })
        {
            var code = App(route, "https://1.1.1.1/");
            Report($"the proxy is gone, {route} {(opens ? "works" : "is closed")}", code != "000" == opens, code);
        }
        // All of them: with one server alive Auto rightly moves to it.
        Root("pkill -9 -f 'sing-box run -c .*exit.json'; pkill -9 -f 'xray run -config .*vpn.json'");
        await Task.Delay(500);
        foreach (var (route, opens) in new[] { (RouteTarget.Vpn, false), (RouteTarget.Direct, true) })
        {
            var code = App(route, "https://1.1.1.1/");
            Report($"the VPN is gone, {route} {(opens ? "works" : "is closed")}", code != "000" == opens, code);
        }

        Console.WriteLine("== the proxy is dead");
        clock.Restart();
        try { await engine.Install(made.Encoded()); Report("says so", false); }
        catch (CoreException e) { Report("says so", e.Message.Contains("What happened") && !e.Message.Contains(there), $"{clock.Elapsed.TotalSeconds:0.0} s: {e.Message}"); }
        Report("nothing goes around", await Tcp(true) != "open");
        opening.Cancel();
        await opener;

        Console.WriteLine("== a port is taken");
        await engine.Stop();
        using (var taken = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp))
        {
            taken.Bind(new IPEndPoint(IPAddress.Loopback, KitExporter.ProbeProxyPort));
            taken.Listen();
            try { await engine.Install(made.Encoded()); Report("says so", false); }
            catch (CoreException e) { Report("says so", e.Message.Contains($"{KitExporter.ProbeProxyPort}"), e.Message); }
        }
        Report("the internet stays open", !HasWall() && await Tcp(true) == "open");
    }

    Console.WriteLine("== emergency off, without the app");
    await engine.Start(config);
    var off = Run("sudo", "bubblezip", "off");
    Report("the wall is gone", off.Code == 0 && !HasWall() && !AtBoot(), off.Text);
    Report("internet, tied to the card", await Tcp(true) == "open");

    Console.WriteLine("== left on, for the removal of the package");
    Report("the service is back", await Until(async () => (await engine.Snapshot()).ServiceReady, 20));
    await engine.Start(config);
    Report("the wall stands", HasWall());
}
catch (Exception e) { Report("the check itself", false, e.ToString()); }
finally { foreach (var p in servers3) if (!p.HasExited) Root($"kill -9 {p.Id}"); }
Console.WriteLine(failures == 0 ? "== all good" : $"== failures: {failures}");
return failures == 0 ? 0 : 1;
