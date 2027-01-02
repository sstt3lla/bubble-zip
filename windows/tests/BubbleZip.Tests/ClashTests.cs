using BubbleZip.Core;

namespace BubbleZip.Tests;

public class ClashTests
{
    static JsonValue Connection(string id, string[] chains, int up, int down, string? path = null) => JsonValue.Obj(
        ("id", id), ("chains", chains), ("upload", up), ("download", down),
        ("metadata", JsonValue.Obj(("processPath", path), ("host", "a.com"), ("destinationIP", "1.2.3.4"), ("destinationPort", "443"), ("network", "tcp"))),
        ("rule", "final"), ("start", "2026-12-26T10:00:00.123456789+03:00"));

    [Fact]
    public void TrafficOutlivesConnections()
    {
        var m = new TrafficMemory();
        string[] vpn = ["nl", "vpn-fastest", "vpn-auto"];
        m.Update([Connection("1", vpn, 10, 20, @"C:\A\Telegram.exe"), Connection("2", ["isp-main"], 1, 1)]);
        var s = m.Update([Connection("2", ["isp-main"], 5, 5)]);
        Assert.Equal(30, s.Bytes["vpn-auto"]);
        Assert.Equal(10, s.Bytes["isp-main"]);
        Assert.Equal(["Telegram.exe"], s.Apps["vpn-auto"]);
        Assert.Equal(1, m.OpenCount);
        Assert.Equal(["1"], ClashApi.ConnectionIds("vpn-fastest", [Connection("1", vpn, 0, 0), Connection("2", ["isp-main"], 0, 0)]));
    }

    [Fact]
    public void ConnectionIsRead()
    {
        var c = ClashApi.Parse(Connection("1", ["nl", "vpn-auto"], 1, 2, @"C:\A\Telegram.exe"));
        Assert.Equal(("Telegram.exe", "a.com", 443, "final"), (c.Process, c.Host, c.Port, c.Rule));
        Assert.Equal(["vpn-auto", "nl"], c.Chain);
        Assert.NotNull(c.Started);
    }

    [Fact]
    public async Task NoServiceIsNoError()
    {
        using var api = new ClashApi("x", port: 1);
        Assert.Null(await api.Traffic(new()));
        Assert.Empty(await api.Connections());
    }

    static CleanestServer.Candidate C(string id, int? score, int? latency = null, bool down = false) => new(id, score, latency, down);

    [Fact]
    public void Cleanest()
    {
        Assert.Null(CleanestServer.Pick([], "a"));
        Assert.Null(CleanestServer.Pick([C("a", null), C("b", 40, down: true)], null));
        Assert.Equal("b", CleanestServer.Pick([C("a", null), C("b", 40)], null));
        // A small difference is not worth a switch.
        Assert.Equal("a", CleanestServer.Pick([C("a", 87), C("b", 92)], "a"));
        Assert.Equal("b", CleanestServer.Pick([C("a", 82), C("b", 92)], "a"));
        Assert.Equal("b", CleanestServer.Pick([C("a", 87, down: true), C("b", 92)], "a"));
        CleanestServer.Candidate[] equal = [C("a", 90, 20), C("b", 90, 300), C("c", 90)];
        Assert.Equal("b", CleanestServer.Pick(equal, "b"));
        Assert.Equal("a", CleanestServer.Pick(equal, null));
    }

    /// <summary>A store that does not answer until it is opened, as a locked keyring.</summary>
    sealed class LockedStore : ISecretStore
    {
        readonly MemorySecretStore inside = new();
        public bool Open;
        MemorySecretStore Inside => Open ? inside : throw new CoreException("locked");
        public string? Get(string key) => Inside.Get(key);
        public void Set(string key, string value) => Inside.Set(key, value);
        public void Delete(string key) => Inside.Delete(key);
    }

    [Fact]
    public void LiveDataSecretIsKeptOnceTheKeyringAnswers()
    {
        var store = new LockedStore();
        var secret = new LiveDataSecret(store);
        var first = secret.Current;
        Assert.Throws<CoreException>(() => secret.Kept());
        store.Open = true;
        Assert.Equal(first, secret.Kept());
        Assert.Equal(first, store.Get(LiveDataSecret.Name));
        Assert.Equal(first, new LiveDataSecret(store).Kept());
    }

    [Fact]
    public void LiveDataSecretKeptBeforeIsTakenBack()
    {
        var store = new LockedStore { Open = true };
        store.Set(LiveDataSecret.Name, "before");
        store.Open = false;
        var secret = new LiveDataSecret(store);
        Assert.Throws<CoreException>(() => secret.Kept());
        store.Open = true;
        Assert.Equal("before", secret.Kept());
        Assert.Equal("before", secret.Current);
    }

    [Fact]
    public async Task EveryRequestAsksForTheSecretAnew()
    {
        using var server = new System.Net.Sockets.TcpListener(System.Net.IPAddress.Loopback, 0);
        server.Start();
        var secret = "one";
        using var api = new ClashApi(() => secret, ((System.Net.IPEndPoint)server.LocalEndpoint).Port);
        async Task<string> Asked()
        {
            var asking = api.Now("vpn-auto");
            using var client = await server.AcceptTcpClientAsync();
            using var reader = new StreamReader(client.GetStream());
            var said = "";
            while (await reader.ReadLineAsync() is { Length: > 0 } line) if (line.StartsWith("Authorization", StringComparison.Ordinal)) said = line;
            await client.GetStream().WriteAsync("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"u8.ToArray());
            await asking;
            return said;
        }
        Assert.Equal("Authorization: Bearer one", await Asked());
        secret = "two";
        Assert.Equal("Authorization: Bearer two", await Asked());
    }
}
