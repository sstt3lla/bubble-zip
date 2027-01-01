using System.Net;
using System.Text;
using BubbleZip.Core;

namespace BubbleZip.Tests;

public sealed class TrafficRaceTests
{
    /// <summary>The window asks for the traffic from several places at once: the two-second pass and the end of every action.</summary>
    [Fact]
    public async Task RequestsAtTheSameTimeDoNotSpoilTheCount()
    {
        const int port = 19877;
        using var server = new HttpListener();
        server.Prefixes.Add($"http://127.0.0.1:{port}/");
        server.Start();
        var n = 0;
        // Every answer has one connection that grows and some that are new; the older an answer, the longer it may take.
        _ = Task.Run(async () =>
        {
            while (server.IsListening)
            {
                HttpListenerContext c;
                try { c = await server.GetContextAsync(); } catch (Exception) { return; }
                var i = Interlocked.Increment(ref n);
                _ = Task.Run(async () =>
                {
                    var all = Enumerable.Range(i, 20).Select(k => $$$"""{"id":"{{{k}}}","chains":["isp-main"],"upload":0,"download":1000,"metadata":{"processPath":"/usr/bin/app{{{k}}}"}}""");
                    var body = Encoding.UTF8.GetBytes($$"""{"connections":[{{string.Join(',', all)}}] }""");
                    if (i % 2 == 1) await Task.Delay(3);
                    c.Response.ContentLength64 = body.Length;
                    c.Response.OutputStream.Write(body);
                    c.Response.Close();
                });
            }
        });
        using var api = new ClashApi("x", port);
        var memory = new TrafficMemory();
        for (var round = 0; round < 100; round++) await Task.WhenAll(Enumerable.Range(0, 4).Select(_ => api.Traffic(memory)));
        var last = await api.Traffic(memory);
        // Each connection carried 1000 bytes and is counted once.
        Assert.Equal((n + 19) * 1000L, last!.Bytes["isp-main"]);
        Assert.Equal(n + 19, last.Apps["isp-main"].Count);
    }
}
