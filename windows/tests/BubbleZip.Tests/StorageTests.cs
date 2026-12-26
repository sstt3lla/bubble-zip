using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using BubbleZip.Core;

namespace BubbleZip.Tests;

public sealed class StorageTests : IDisposable
{
    readonly string dir = Directory.CreateTempSubdirectory("bz-store-").FullName;
    public void Dispose() => Directory.Delete(dir, true);

    // DPAPI exists only on Windows; the file logic is the same with any cipher.
    static byte[] Flip(byte[] b) => b.Select(x => (byte)(x ^ 0x5A)).ToArray();
    FileSecretStore Secrets() => new(Path.Combine(dir, "secrets.dat"), Flip, Flip);

    [Fact]
    public void RoundTripWithoutSecretsOnDisk()
    {
        var data = SampleData.Make(Secrets());
        var store = new DataStore(dir);
        store.Save(SecretFields.Strip(data, Secrets()));
        Assert.Equal("185.143.0.12", data.Proxies[0].Host);
        foreach (var file in Directory.GetFiles(dir))
            foreach (var secret in new[] { "sandbox-password", "185.143.0.12", "\"alex\"", "00000000-0000-4000" })
                Assert.DoesNotContain(secret, File.ReadAllText(file, Encoding.Latin1));
        var back = store.Load()!;
        SecretFields.Hydrate(back, Secrets());
        DataStore a = new(Path.Combine(dir, "a")), b = new(Path.Combine(dir, "b"));
        a.Save(data);
        b.Save(back);
        Assert.Equal(File.ReadAllText(a.FilePath), File.ReadAllText(b.FilePath));
        Assert.Equal("sandbox-password", Secrets().Get(back.Proxies[0].SecretKey));
        Assert.Empty(Directory.GetFiles(dir, "*.tmp"));
    }

    [Fact]
    public void DamagedSecretsAreNeverOverwritten()
    {
        var path = Path.Combine(dir, "secrets.dat");
        File.WriteAllText(path, "damaged");
        Assert.Throws<SecretsUnreadableException>(() => Secrets().Get("a"));
        Assert.Throws<SecretsUnreadableException>(() => Secrets().Set("a", "b"));
        Assert.Equal("damaged", File.ReadAllText(path));
    }

    [Fact]
    public void LostSecretsStopTheStart()
    {
        var secrets = new MemorySecretStore();
        var data = SampleData.Make(secrets);
        SecretFields.Check(data, RoutingMode.Split, secrets);
        secrets.Delete(data.ActiveProxy!.SecretKey);
        Assert.Throws<SecretMissingException>(() => SecretFields.Check(data, RoutingMode.Proxy, secrets));
        SecretFields.Check(data, RoutingMode.Vpn, secrets);
        secrets.Delete(data.ActiveVpn!.OutboundsSecretKey);
        Assert.Throws<SecretMissingException>(() => SecretFields.Check(data, RoutingMode.Vpn, secrets));
    }

    [Fact]
    public void DamagedDocumentIsSetAside()
    {
        var store = new DataStore(dir);
        Assert.Null(store.Load());
        File.WriteAllText(store.FilePath, "{");
        Assert.Throws<JsonException>(() => store.Load());
        store.QuarantineDamagedFile();
        Assert.Null(store.Load());
        Assert.Single(Directory.GetFiles(dir, "state.damaged-*.json"));
    }

    /// <summary>Every text in the code has a Russian translation.</summary>
    [Fact]
    public void EveryTextIsTranslated()
    {
        const string hole = """\{(?:[^{}"]|"[^"]*")*\}""";
        var root = AppContext.BaseDirectory;
        while (!File.Exists(Path.Combine(root, "BubbleZip.slnx"))) root = Path.GetDirectoryName(root)!;
        var checkedTexts = 0;
        var missing = new SortedSet<string>();
        void Check(string key)
        {
            checkedTexts++;
            if (!Localizer.RussianTexts.ContainsKey(Regex.Unescape(key))) missing.Add(key);
        }
        foreach (var file in Directory.GetFiles(Path.Combine(root, "src"), "*.cs", SearchOption.AllDirectories))
        {
            var code = File.ReadAllText(file);
            foreach (Match m in Regex.Matches(code, """\bL\("((?:[^"\\]|\\.)*)"\)""")) Check(m.Groups[1].Value);
            foreach (Match m in Regex.Matches(code, "\\bLF\\(\\$\"((?:[^\"{]|" + hole + ")*)\"\\)")) Check(Regex.Replace(m.Groups[1].Value, hole, "%@"));
        }
        Assert.True(checkedTexts > 80, $"only {checkedTexts} texts found");
        Assert.True(missing.Count == 0, string.Join("\n", missing));
    }
}
