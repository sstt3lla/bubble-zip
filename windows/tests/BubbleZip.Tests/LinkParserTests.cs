using System.Text;
using BubbleZip.Core;

namespace BubbleZip.Tests;

/// <summary>The same examples as the Mac app's CoreTests, RoundSixTests, RoundSevenTests and ServiceHelpersTests.</summary>
public class LinkParserTests
{
    static ProxyDraft? Draft(string s, ProxyScheme? scheme = null) => (LinkParser.Detect(s, scheme) as DetectedLink.Proxy)?.Draft;
    static string? Sub(string s) => (LinkParser.Detect(s) as DetectedLink.Subscription)?.Url;
    static string? Invalid(string s) => (LinkParser.Detect(s) as DetectedLink.Invalid)?.Reason;

    [Fact]
    public void SocksWithCredentials() => Assert.Equal(
        new ProxyDraft(ProxyScheme.Socks5, "185.143.0.12", 1080, "alex", "se:cret", "Main Proxy"),
        Draft("socks5://alex:se:cret@185.143.0.12:1080#Main%20Proxy"));

    [Fact]
    public void HttpProxyVersusSubscription()
    {
        Assert.Equal(ProxyScheme.Http, Draft("http://u:p@1.2.3.4:3128")?.Scheme);
        Assert.NotNull(Sub("https://lumen.example/sub/abc"));
        Assert.NotNull(Sub("http://sub.example:8080/api/sub?token=1"));
    }

    [Theory]
    [InlineData("")]
    [InlineData("hello world")]
    [InlineData("ftp://x")]
    [InlineData("socks5://host")]
    [InlineData("socks5://host:99999")]
    [InlineData("happ-unknown://x")]
    public void InvalidInputs(string s) => Assert.NotNull(Invalid(s));

    [Theory]
    [InlineData("alex:pa:ss@185.143.0.12:1080")]
    [InlineData("185.143.0.12:1080:alex:pa:ss")]
    [InlineData("185.143.0.12:1080@alex:pa:ss")]
    public void ProviderFormats(string s) => Assert.Equal(new ProxyDraft(ProxyScheme.Socks5, "185.143.0.12", 1080, "alex", "pa:ss"), Draft(s));

    [Fact]
    public void OtherBareForms()
    {
        Assert.Equal(new ProxyDraft(ProxyScheme.Socks5, "proxy.example.com", 8000, "alex", "secret"), Draft("alex:secret:proxy.example.com:8000"));
        Assert.Null(Draft("185.143.0.12:1080")?.Username);
    }

    [Fact]
    public void PickerDecidesTheType()
    {
        Assert.Equal(ProxyScheme.Socks5, Draft("alex:p@185.143.0.12:1080")?.Scheme);
        Assert.Equal(ProxyScheme.Http, Draft("alex:p@185.143.0.12:1080", ProxyScheme.Http)?.Scheme);
        Assert.Equal(ProxyScheme.Http, LinkParser.ExplicitProxyScheme("http://alex:p@185.143.0.12:8080"));
        Assert.Equal(ProxyScheme.Socks5, LinkParser.ExplicitProxyScheme("socks5://185.143.0.12:1080"));
        Assert.Null(LinkParser.ExplicitProxyScheme("alex:p@185.143.0.12:1080"));
        Assert.IsType<DetectedLink.Subscription>(LinkParser.Detect("https://lumen.example/sub/x", ProxyScheme.Http));
    }

    [Theory]
    [InlineData("happ://add/https://sub.example.com/abc123")]
    [InlineData("HAPP://add/https://sub.example.com/abc123")]
    [InlineData("v2raytun://import/https://sub.example.com/abc123")]
    [InlineData("clash://install-config?url=https%3A%2F%2Fsub.example.com%2Fabc123")]
    [InlineData("sing-box://import-remote-profile?url=https%3A%2F%2Fsub.example.com%2Fabc123#Name")]
    [InlineData("hiddify://import/https%3A%2F%2Fsub.example.com%2Fabc123")]
    [InlineData("https://sub.example.com/abc123")]
    public void ClientLinksUnwrap(string s) => Assert.Equal("https://sub.example.com/abc123", Sub(s));

    [Fact]
    public void WrappedVlessIsStillVless() => Assert.IsType<DetectedLink.Server>(
        LinkParser.Detect("happ://add/vless://11111111-1111-1111-1111-111111111111@example.com:443?security=tls#x"));

    [Fact]
    public void EncryptedHappLinkIsExplained()
    {
        Assert.Contains("encrypted Happ link", Invalid("happ://crypt3/AbCdEf=="));
        Assert.NotNull(Invalid("happ://crypt4/xyz"));
    }

    [Fact]
    public void VlessRealityAndUnsupported()
    {
        var ok = LinkParser.ParseVless("vless://uuid-1@203.0.113.2:443?security=reality&sni=a.com&fp=chrome&pbk=KEY&sid=ab&type=grpc&serviceName=svc#NL%202");
        Assert.Equal("NL 2", ok.Name);
        Assert.Equal("KEY", ok.Outbound?["tls"]?["reality"]?["public_key"]?.Str);
        Assert.Equal("svc", ok.Outbound?["transport"]?["service_name"]?.Str);
        var x = LinkParser.ParseVless("vless://u@h.example:443?type=quic#X");
        Assert.Null(x.Outbound);
        Assert.False(x.IsMalformed);
        Assert.Equal("They use the quic transport", x.UnsupportedReason);
        Assert.Null(LinkParser.ParseVless("vless://u@h.example:443?security=reality#R").Outbound);
    }

    [Theory]
    [InlineData("vless://nohost")]
    [InlineData("vless://@example.com:443")]
    [InlineData("vless://11111111-1111-4111-8111-111111111111@example.com")]
    public void BrokenLinksAreMarked(string link) => Assert.True(LinkParser.ParseVless(link).IsMalformed);

    [Fact]
    public void Subscriptions()
    {
        var links = LinkParser.SubscriptionLinks(SampleData.LumenSubscription);
        Assert.Equal(13, links.Count);
        var (servers, outbounds) = LinkParser.Servers(links);
        Assert.Equal(4, servers.Count(s => s.IsSupported));
        Assert.Equal(4, outbounds.Count);
        const string body = "tuic://a:b@example.com:443\nanytls://pass@example.com:443#x\n";
        foreach (var text in new[] { body, Convert.ToBase64String(Encoding.UTF8.GetBytes(body)) })
            Assert.Equal(["tuic", "anytls"], Assert.Throws<OtherProtocolsException>(() => LinkParser.SubscriptionLinks(text)).Protocols);
        Assert.Throws<NoServersException>(() => LinkParser.SubscriptionLinks("garbage"));
    }

    [Theory]
    [InlineData("Netherlands 2", "vless-1-netherlands-2")]
    [InlineData("🇩🇪 Germany | Fast #1", "vless-1-germany-fast-1")]
    [InlineData("  --x--  ", "vless-1-x")]
    [InlineData("Очень длинное имя сервера", "vless-1")]
    [InlineData("ABCDEFGHIJKLMNOPQRSTUVWXYZ-tail", "vless-1-abcdefghijklmnopqrst")]
    public void Slugs(string name, string expected) => Assert.Equal(expected, LinkParser.Slug(name, 1));
}
