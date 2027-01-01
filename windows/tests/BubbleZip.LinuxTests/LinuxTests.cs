using System.Net;
using System.Text.RegularExpressions;
using BubbleZip.Core;
using BubbleZip.Service;

namespace BubbleZip.LinuxTests;

public class WallTests
{
    static readonly string Rules = Wall.Rules(991, [(IPAddress.Parse("203.0.113.5"), 443), (IPAddress.Parse("203.0.113.5"), 443), (IPAddress.Parse("2001:db8::5"), 8443)]);

    [Fact] public void ClosesEveryDirection() => Assert.Equal(3, Regex.Count(Rules, @"type filter hook (output|input|forward) priority filter; policy drop;"));

    [Fact] public void ReplacesTheOldWallInOneStep() => Assert.Matches(@"\Atable inet bubblezip \{\s*\}\s*delete table inet bubblezip\s*table inet bubblezip \{", Rules);

    [Fact] public void OpensTheExactAddressAndPortOfAServer()
    {
        Assert.Single(Regex.Matches(Rules, Regex.Escape("ip daddr 203.0.113.5 meta l4proto { tcp, udp } th dport 443 accept")));
        Assert.Contains("ip6 daddr 2001:db8::5 meta l4proto { tcp, udp } th dport 8443 accept", Rules);
    }

    [Fact] public void TheRoutersPortsAreClosedBeforeTheLocalNetworkOpens() =>
        Assert.True(Rules.IndexOf("53, 80, 443, 853, 5351, 1900 } drop", StringComparison.Ordinal) is > 0 and var drop && drop < Rules.IndexOf("169.254.0.0/16", StringComparison.Ordinal));

    [Fact] public void NamesAreRefusedAfterTheServersAndBeforeTheLocalNetwork()
    {
        var (udp, tcp) = (Rules.IndexOf("udp dport { 53, 853 } reject\n", StringComparison.Ordinal), Rules.IndexOf("tcp dport { 53, 853 } reject with tcp reset\n", StringComparison.Ordinal));
        Assert.True(Rules.IndexOf("jump servers", StringComparison.Ordinal) < udp && udp < tcp && tcp < Rules.IndexOf("1900 } drop", StringComparison.Ordinal));
    }

    [Fact] public void OnlyTheEnginesGetOut() => Assert.Contains("meta skuid 991 ct mark set", Rules);
}

public class SystemTests
{
    [Fact] public void ReadsAListener()
    {
        const string line = "   0: 0100007F:1F90 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 123456 1 0000000000000000 100 0 0 10 0";
        Assert.Equal("socket:[123456]", Native.Listener(line, 8080));
        Assert.Null(Native.Listener(line, 8081));
        Assert.Null(Native.Listener(line.Replace(" 0A ", " 01 "), 8080)); // connected, not listening
    }

    [Fact] public void ReadsAPerson()
    {
        Assert.Equal(new("alex", 1000, 1000, "/home/alex"), Native.ParsePerson("alex:x:1000:1000:Alex,,,:/home/alex:/bin/bash"));
        Assert.Null(Native.ParsePerson(""));
    }

    [Fact] public void ReadsServices()
    {
        var found = OtherPrograms.ParseServices(["wg-quick@home.service loaded active exited WireGuard", "openvpn.service loaded active exited OpenVPN"], ["wg-quick@home.service enabled enabled", "nordvpnd.service enabled enabled"]);
        Assert.Equal(["nordvpnd.service", "wg-quick@home.service"], found.Select(s => s.Name));
        Assert.Equal([false, true], found.Select(s => s.Running));
    }

    [Fact] public void ReadsConnections() => Assert.Equal(["Work: main", "home"], OtherPrograms.ParseConnections("802-3-ethernet:Wired\nvpn:Work\\: main\nwireguard:home\ntun:tun0\n"));

    [Fact] public void AutostartGoesOffAndComesBackAsItWas()
    {
        var folder = Directory.CreateTempSubdirectory().FullName;
        var file = Path.Combine(folder, "vpn.desktop");
        const string text = "[Desktop Entry]\nType=Application\nExec=/opt/vpn/vpn\n";
        File.WriteAllText(file, text);
        bool Starts() => DesktopFile.Parse(File.ReadAllText(file)) is { Hidden: false };
        Assert.Equal(0, OtherPrograms.Autostart(folder, false, "vpn.desktop"));
        Assert.False(Starts());
        OtherPrograms.Autostart(folder, false, "vpn.desktop"); // twice is the same as once
        OtherPrograms.Autostart(folder, true, "vpn.desktop");
        Assert.Equal(text, File.ReadAllText(file));
        // One of the system: the person's own file hides it and is gone afterwards.
        OtherPrograms.Autostart(folder, false, "system.desktop");
        Assert.True(DesktopFile.Parse(File.ReadAllText(Path.Combine(folder, "system.desktop")))!.Hidden);
        OtherPrograms.Autostart(folder, true, "system.desktop");
        Assert.False(File.Exists(Path.Combine(folder, "system.desktop")));
        Assert.Equal(2, OtherPrograms.Autostart(folder, false, "../evil.desktop"));
    }
}

public class CoreTests
{
    [Theory]
    [InlineData("env A=1 \"/opt/a b/c\" %U", "/opt/a b/c")]
    [InlineData("/usr/bin/firefox %u", "/usr/bin/firefox")]
    [InlineData("", null)]
    public void FindsTheProgram(string exec, string? program) => Assert.Equal(program, DesktopFile.Program(exec));

    [Theory]
    [InlineData("/opt/google/chrome/chrome", "^/opt/google/")]
    [InlineData("/snap/firefox/123/usr/lib/firefox/firefox", "^/snap/firefox/")]
    [InlineData("/usr/lib/x86_64-linux-gnu/app", "/usr/lib/x86_64-linux-gnu/app")]
    [InlineData("/usr/bin/curl", "/usr/bin/curl")]
    public void AppsAreMatchedByFolderOrFile(string path, string value) => Assert.Equal([value], new AppTarget(path, "x").RuleValues);

    [Theory]
    [InlineData("curl", "/usr/bin/curl", true)]
    [InlineData("curl", "/usr/bin/mycurl", false)]
    [InlineData("Telegram", "/opt/telegram/telegram", true)]
    [InlineData("/usr/bin/curl", "/usr/bin/curl", true)]
    [InlineData("/usr/bin/curl", "/home/a/usr/bin/curl", false)]
    public void PatternsMeetThePathsOfTheKernel(string value, string path, bool meets) => Assert.Equal(meets, Regex.IsMatch(path, KitExporter.ProgramPattern(value, linux: true)));

    [Theory]
    [InlineData("de_DE.UTF-8", "DE")]
    [InlineData("ca_ES@valencia", "ES")]
    [InlineData("C.UTF-8", null)]
    [InlineData(null, null)]
    public void TheCountryOfTheFormats(string? locale, string? country) => Assert.Equal(country, DeviceRegion.LocaleCountry(locale));

    [Fact] public void TheInstallerOfLinux()
    {
        Assert.Equal("Bubble-Zip-2.7.8-amd64.deb", UpdateChecker.InstallerName("2.7.8", "x64", linux: true));
        Assert.Equal("Bubble-Zip-2.7.8-arm64.deb", UpdateChecker.InstallerName("2.7.8", "arm64", linux: true));
        Assert.Equal("Bubble-Zip-2.7.8-x64.exe", UpdateChecker.InstallerName("2.7.8", "x64", linux: false));
    }

    [Fact] public void LinuxTextsDoNotNameWindowsAndKeepTheirPlaces()
    {
        foreach (var l in new[] { AppLanguage.En, AppLanguage.Ru })
            foreach (var (key, text) in Localizer.LinuxTexts(l))
            {
                Assert.DoesNotContain("Windows", text);
                Assert.Equal(Regex.Count(key, "%@"), Regex.Count(text, "%@"));
            }
        Assert.Equal(Localizer.LinuxTexts(AppLanguage.En).Keys.Order(), Localizer.LinuxTexts(AppLanguage.Ru).Keys.Order());
    }
}
