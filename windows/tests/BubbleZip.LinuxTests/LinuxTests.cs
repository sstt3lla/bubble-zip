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
    [InlineData("/opt/google/chrome/chrome", "^/opt/google/chrome/")]
    [InlineData("/home/me/.local/bin/tool", "/home/me/.local/bin/tool")]
    [InlineData("/home/me/Downloads/tool", "/home/me/Downloads/tool")]
    [InlineData("/home/me/.config/discord/0.0.75/Discord", "^/home/me/\\.config/discord/")]
    [InlineData("/app/bin/telegram-desktop", "telegram-desktop")]
    [InlineData("/snap/firefox/123/usr/lib/firefox/firefox", "^/snap/firefox/")]
    [InlineData("/usr/lib/x86_64-linux-gnu/app", "/usr/lib/x86_64-linux-gnu/app")]
    [InlineData("/usr/bin/curl", "/usr/bin/curl")]
    public void AppsAreMatchedByFolderOrFile(string path, string value) => Assert.Equal([value], new AppTarget(path, "x").RuleValues);

    [Theory]
    [InlineData("curl", "/usr/bin/curl", true)]
    [InlineData("curl", "/usr/bin/mycurl", false)]
    [InlineData("Telegram.exe", "/opt/telegram/Telegram", true)] // a list made on Windows
    [InlineData("python3", "/usr/bin/python3.12", true)]
    [InlineData("python3", "/usr/bin/python3-config", false)]
    [InlineData("chrome", "/opt/google/chrome/chrome (deleted)", true)] // replaced by an update while it is open
    [InlineData("^/.+/claude/versions/", "/home/me/.local/share/claude/versions/2.1.3", true)]
    [InlineData("telegram-desktop", "/app/bin/telegram-desktop", true)]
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

    [Fact] public void AnAppImageIsFoundWhereItMountsItself()
    {
        var values = new AppTarget("/home/me/Apps/Obsidian-1.8.AppImage", "Obsidian").RuleValues;
        bool Hits(string path) => values.Any(v => Regex.IsMatch(path, KitExporter.ProgramPattern(v, linux: true)));
        Assert.True(Hits("/tmp/.mount_ObsidiXk2p9a/obsidian"));
        Assert.False(Hits("/tmp/.mount_OtherAXk2p9a/other"));
    }

    [Theory]
    [InlineData("^/snap/firefox/", "firefox")]
    [InlineData("^/.+/claude/versions/", "claude")]
    [InlineData("/usr/bin/gedit", "gedit")]
    public void ARuleReadsAsItsProgram(string value, string label) => Assert.Equal(label, AppTarget.Label(value));

    [Theory]
    [InlineData("env BAMF_DESKTOP_FILE_HINT=/x.desktop /snap/bin/firefox %u", "/snap/firefox/current/firefox")]
    [InlineData("/usr/bin/flatpak run --branch=stable --command=telegram-desktop --file-forwarding org.telegram.desktop -- @@u %u @@", "/app/bin/telegram-desktop")]
    [InlineData("/no/such/program", null)]
    public void CommandsOfTheMenu(string exec, string? program) => Assert.Equal(program, LinuxApps.Program(exec));

    [Theory]
    [InlineData("wg-quick@wg0", "WireGuard")]
    [InlineData("v2raya", "v2rayA")]
    [InlineData("hysteria-server", "Hysteria")]
    [InlineData("cups", null)]
    public void ServicesOfOtherVpns(string service, string? program) => Assert.Equal(program, VpnCatalog.Match(service));

    [Fact] public void UfwThatClosesOutgoingIsSeen()
    {
        Assert.True(OtherPrograms.UfwCloses("ENABLED=yes\n", "IPV6=yes\nDEFAULT_OUTPUT_POLICY=\"DROP\"\n"));
        Assert.False(OtherPrograms.UfwCloses("ENABLED=no\n", "DEFAULT_OUTPUT_POLICY=\"DROP\"\n"));
        Assert.False(OtherPrograms.UfwCloses("ENABLED=yes\n", "DEFAULT_OUTPUT_POLICY=\"ACCEPT\"\n"));
        Assert.False(OtherPrograms.UfwCloses(null, null));
    }

    [Fact] public void PasswordsAreReadableOnlyWithTheKeyring()
    {
        var dir = Directory.CreateTempSubdirectory("bz-secrets").FullName;
        var tool = KeyringSecrets.Tool;
        string? kept = null;
        var broken = false;
        KeyringSecrets.Forget();
        KeyringSecrets.Tool = (a, input) =>
        {
            if (broken) return (1, "", "Cannot autolaunch D-Bus");
            if (a[0] == "store") { kept = input; return (0, "", ""); }
            return kept is null ? (1, "", "") : (0, kept, "");
        };
        try
        {
            var file = dir + "/secrets.dat";
            FileSecretStore.WithKeyring(file).Set("proxy", "made-up");
            Assert.Equal("made-up", FileSecretStore.WithKeyring(file).Get("proxy"));
            Assert.DoesNotContain("made-up", File.ReadAllText(file));
            var before = File.ReadAllBytes(file);
            // The key is gone: reported, and the file stays for the day it is back.
            (var key, kept) = (kept, null);
            KeyringSecrets.Forget();
            Assert.Throws<SecretsUnreadableException>(() => FileSecretStore.WithKeyring(file).Get("proxy"));
            Assert.Throws<SecretsUnreadableException>(() => FileSecretStore.WithKeyring(file).Set("other", "x"));
            Assert.Equal(before, File.ReadAllBytes(file));
            kept = key;
            broken = true;
            Assert.Throws<CoreException>(() => FileSecretStore.WithKeyring(dir + "/new.dat").Set("a", "b"));
            Assert.False(File.Exists(dir + "/new.dat"));
        }
        finally { KeyringSecrets.Tool = tool; KeyringSecrets.Forget(); Directory.Delete(dir, true); }
    }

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
