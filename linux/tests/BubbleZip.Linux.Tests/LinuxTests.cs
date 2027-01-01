using System.Net;
using System.Runtime.CompilerServices;
using System.Text.RegularExpressions;
using BubbleZip.Core;
using BubbleZip.Service;

namespace BubbleZip.Linux.Tests;

/// <summary>What differs from Windows. Everything else is checked by windows/tests.</summary>
public partial class LinuxTests
{
    [ModuleInitializer] internal static void Choose() => Os.IsLinux = true;

    static bool Hits(string value, string path) => Regex.IsMatch(path, KitExporter.ProgramPattern(value));

    [Theory]
    [InlineData("curl", "/usr/bin/curl", true)]
    [InlineData("curl", "/usr/bin/curlie", false)]
    [InlineData("url", "/usr/bin/curl", false)]
    [InlineData("Telegram.exe", "/opt/telegram/Telegram", true)] // a list made on Windows
    [InlineData("python3", "/usr/bin/python3.12", true)]
    [InlineData("python3", "/usr/bin/python3-config", false)]
    [InlineData("chrome", "/opt/google/chrome/chrome (deleted)", true)] // replaced by an update while it is open
    [InlineData("/usr/bin/git", "/usr/bin/git", true)]
    [InlineData("/usr/bin/git", "/home/me/usr/bin/git", false)]
    public void RulesFindPrograms(string value, string path, bool hit) => Assert.Equal(hit, Hits(value, path));

    [Theory]
    [InlineData("/opt/google/chrome/chrome", "^/opt/google/chrome/", "chrome")]
    [InlineData("/snap/firefox/4173/usr/lib/firefox/firefox", "^/snap/firefox/[^/]+/", "firefox")]
    [InlineData("/usr/bin/gedit", "/usr/bin/gedit", "gedit")]
    [InlineData("/home/me/.local/bin/tool", "/home/me/.local/bin/tool", "tool")]
    [InlineData("/home/me/Downloads/tool", "/home/me/Downloads/tool", "tool")]
    [InlineData("/home/me/.config/discord/0.0.75/Discord", "^/home/me/\\.config/discord/", "discord")]
    [InlineData("/app/bin/telegram-desktop", "telegram-desktop", "telegram-desktop")]
    public void AnAppBecomesARule(string path, string value, string label)
    {
        var values = new AppTarget(path, "x").RuleValues;
        Assert.Equal([value], values);
        Assert.Equal(label, AppTarget.Label(values[0]));
        Assert.True(Hits(value, path));
        Assert.True(RuleValidation.IsValid(value, MatchKind.App));
    }

    [Fact]
    public void AnAppImageIsFoundWhereItMountsItself()
    {
        var values = new AppTarget("/home/me/Apps/Obsidian-1.8.AppImage", "Obsidian").RuleValues;
        Assert.Contains(values, v => Hits(v, "/tmp/.mount_ObsidiXk2p9a/obsidian"));
        Assert.DoesNotContain(values, v => Hits(v, "/tmp/.mount_OtherAXk2p9a/other"));
    }

    [Fact]
    public void StarterRulesHaveLinuxNames()
    {
        var names = SampleData.DefaultRuleSets().SelectMany(s => s.Rules).Where(r => r.Kind == MatchKind.App).SelectMany(r => r.Values).ToList();
        Assert.DoesNotContain(names, n => n.EndsWith(".exe", StringComparison.Ordinal));
        Assert.Contains(names, n => Hits(n, "/home/me/.local/share/claude/versions/2.1.3"));
        Assert.Equal("claude", AppTarget.Label("^/.+/claude/versions/"));
    }

    // MARK: app menu

    [Theory]
    [InlineData("env BAMF_DESKTOP_FILE_HINT=/x.desktop /snap/bin/firefox %u", "/snap/firefox/current/firefox")]
    [InlineData("/usr/bin/flatpak run --branch=stable --command=telegram-desktop --file-forwarding org.telegram.desktop -- @@u %u @@", "/app/bin/telegram-desktop")]
    [InlineData("/usr/bin/python3 /usr/share/x/main.py", null)] // a rule would take every Python program
    [InlineData("/no/such/program", null)]
    public void CommandsOfTheMenu(string exec, string? program) => Assert.Equal(program, LinuxApps.Program(exec));

    [Fact]
    public void AScriptLeadsToItsProgram()
    {
        var dir = Directory.CreateTempSubdirectory("bz-apps").FullName;
        try
        {
            File.WriteAllText(dir + "/start", "#!/bin/sh\nexec /usr/bin/env FOO=1 /usr/bin/getent \"$@\"\n");
            File.CreateSymbolicLink(dir + "/link", "/usr/bin/getent");
            Assert.Equal("/usr/bin/getent", LinuxApps.Program($"\"{dir}/link\" %U"));
        }
        finally { Directory.Delete(dir, true); }
    }

    [Fact]
    public void EntriesOfTheMenu()
    {
        string[] file = ["[Desktop Entry]", "Name=Files", "Name[ru]=Файлы", "Exec=nautilus --new", "Icon=x", "[Desktop Action new]", "Name=New", "Exec=other"];
        Assert.Equal(("Файлы", "nautilus --new", "x"), LinuxApps.Entry(file, "ru"));
        Assert.Equal("Files", LinuxApps.Entry(file, "en")!.Value.Name);
        Assert.Null(LinuxApps.Entry([.. file[..5], "NoDisplay=true"], "en"));
        Assert.Equal(["/opt/My App/run", "--x", "%U"], LinuxApps.Words("\"/opt/My App/run\" --x %U"));
    }

    // MARK: passwords

    [Fact]
    public void PasswordsAreReadableOnlyWithTheKeyring()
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
            FileSecretStore.ForCurrentUser(file).Set("proxy", "hunter2");
            Assert.Equal("hunter2", FileSecretStore.ForCurrentUser(file).Get("proxy"));
            Assert.DoesNotContain("hunter2", File.ReadAllText(file));
            Assert.Equal(UnixFileMode.UserRead | UnixFileMode.UserWrite, File.GetUnixFileMode(file));
            var before = File.ReadAllBytes(file);
            // The key is gone: reported, and the file stays for the day it is back.
            (var key, kept) = (kept, null);
            KeyringSecrets.Forget();
            Assert.Throws<SecretsUnreadableException>(() => FileSecretStore.ForCurrentUser(file).Get("proxy"));
            Assert.Throws<SecretsUnreadableException>(() => FileSecretStore.ForCurrentUser(file).Set("other", "x"));
            Assert.Equal(before, File.ReadAllBytes(file));
            kept = key;
            broken = true;
            Assert.Throws<CoreException>(() => FileSecretStore.ForCurrentUser(dir + "/new.dat").Set("a", "b"));
            Assert.False(File.Exists(dir + "/new.dat"));
        }
        finally { KeyringSecrets.Tool = tool; KeyringSecrets.Forget(); Directory.Delete(dir, true); }
    }

    // MARK: the wall

    [Fact]
    public void TheWallClosesEverythingElse()
    {
        var text = Wall.Text(991, [(IPAddress.Parse("198.51.100.7"), 443), (IPAddress.Parse("2001:db8::7"), 8443)]);
        Assert.Equal(3, Regex.Matches(text, "policy drop").Count);
        Assert.Contains("meta skgid 991 accept", text);
        Assert.Contains("ip daddr 198.51.100.7 meta l4proto { tcp, udp } th dport 443 accept", text);
        Assert.Contains("ip6 daddr 2001:db8::7 meta l4proto { tcp, udp } th dport 8443 accept", text);
        Assert.DoesNotContain("oif ", text); // saved for the next start: no adapter of this one
        Assert.True(text.IndexOf("comment \"router\"", StringComparison.Ordinal) < text.IndexOf("comment \"local network\"", StringComparison.Ordinal));
        var going = text[text.IndexOf("chain going-out", StringComparison.Ordinal)..text.IndexOf("chain coming-in", StringComparison.Ordinal)];
        Assert.DoesNotContain("ct state", going); // an old connection is no reason to go around
        Assert.Contains("oif 12 accept", Wall.Text(991, [], tunnel: 12));
    }

    // MARK: other programs

    [Fact]
    public void ServicesAndVpnsAreRead()
    {
        var services = OtherPrograms.ReadServices("Id=nordvpnd.service\nDescription=NordVPN Daemon\nActiveState=active\nUnitFileState=enabled\n\nId=wg-quick@wg0.service\nDescription=WireGuard\nActiveState=inactive\nUnitFileState=enabled\n\nId=cups.service\nActiveState=active\nUnitFileState=enabled\n");
        Assert.Equal(3, services.Count);
        var programs = VpnCatalog.Programs([new(1, "hiddify", "/usr/share/hiddify/hiddify"), new(2, "BubbleZip", "/usr/lib/bubblezip/BubbleZip")], services, [new("1000", "happ.desktop", "env A=1 /opt/happ/Happ --tray")], "/usr/lib/bubblezip");
        Assert.Equal(["Happ", "Hiddify", "NordVPN", "WireGuard"], programs.Select(p => p.Name));
        Assert.Equal([("My: VPN", "tun0")], OtherPrograms.ReadVpns("Home:802-11-wireless:wlan0\nMy\\: VPN:vpn:tun0\n"));
    }

    [Fact]
    public void AutostartIsTurnedOffWithoutLosingTheEntry()
    {
        const string entry = "[Desktop Entry]\nType=Application\nExec=/opt/happ/Happ --tray\nHidden=false\n";
        Assert.Equal("/opt/happ/Happ --tray", OtherPrograms.CommandOf(entry));
        var off = OtherPrograms.TurnedOff(entry, "Happ");
        Assert.Null(OtherPrograms.CommandOf(off));
        Assert.Contains("Exec=/opt/happ/Happ --tray", off);
        Assert.Null(OtherPrograms.CommandOf(OtherPrograms.TurnedOff(null, "Happ")));
    }

    // MARK: texts

    [Fact]
    public void NoTextSpeaksOfWindows()
    {
        try
        {
            foreach (var language in new[] { AppLanguage.En, AppLanguage.Ru })
            {
                Localizer.Choice = language;
                // The guard, the scripts and the open firewall were only ever on Windows, and are never found here.
                foreach (var key in Localizer.RussianTexts.Keys.Where(k => Regex.IsMatch(k, "Windows|PowerShell|Start menu") && !k.Contains("Windows Firewall") && !k.Contains("how Windows comes")))
                    Assert.DoesNotMatch("Windows|PowerShell|Start menu|Пуск", Localizer.L(key));
            }
        }
        finally { Localizer.Choice = null; }
    }

    [Fact]
    public void AnUpdateIsADebPackage() => Assert.Equal("Bubble-Zip-2.8.0-amd64.deb", UpdateChecker.InstallerName("2.8.0", "x64"));
}
