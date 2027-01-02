using BubbleZip.Core;
using Reason = BubbleZip.Core.UpdateRefusedException.Reason;

namespace BubbleZip.Tests;

public sealed class UpdateTests : IDisposable
{
    readonly string dir = Directory.CreateTempSubdirectory("bz-sig-").FullName;
    public void Dispose() => Directory.Delete(dir, true);

    // Made on a Mac with CryptoKit for the version 2.5.0 of a file that holds "new"; the private half was not kept.
    const string TestPublic = "f030PFy5uUcHkgMB4qceVZMvHlw5LerbRbOclEswzMw=";
    const string Signature = "NxXGPecR3DGLjMwtU84N/ZSOctwnHodZeG28PVBxBXTF+HtpGF8J13X1NzT/b6ea40N0MYPXeH8cO+uKNmacDg==";

    string Package(string text)
    {
        var path = Path.Combine(dir, text + ".exe");
        File.WriteAllText(path, text);
        return path;
    }

    const string Body = "## Скачать\n- Ссылка\n## Что нового в 2.7.8\n- Один\n- Два\n## What’s new in 2.7.8\n- One\n### Package\n- Inside";

    [Fact]
    public void NotesInTheLanguageOfTheApp()
    {
        Assert.Equal(["Один", "Два"], UpdateChecker.Notes(Body, AppLanguage.Ru));
        Assert.Equal(["One"], UpdateChecker.Notes(Body, AppLanguage.En));
        Assert.Equal(["One"], UpdateChecker.Notes("## What's new\n- One", AppLanguage.Ru));
        Assert.Equal(["Один", "Два"], UpdateChecker.NotesOfInstalled("2.7.8", Body, AppLanguage.Ru));
        Assert.Empty(UpdateChecker.NotesOfInstalled("2.7.9", Body, AppLanguage.Ru));
    }

    [Theory]
    [InlineData(null, "2.7.8", true, true)]
    [InlineData(null, "2.7.8", false, false)]
    [InlineData("2.7.8", "2.7.9", true, true)]
    [InlineData("2.7.8", "2.7.8", true, false)]
    [InlineData("2.7.9", "2.7.8", true, false)]
    public void SaysOnceThatItWasUpdated(string? last, string current, bool setUp, bool says) =>
        Assert.Equal(says, UpdateChecker.WasUpdated(last, current, setUp));

    [Fact]
    public void AcceptsWhatTheMacSigned() => UpdateSignature.Verify(Package("new"), "2.5.0", Signature + "\n", "2.4.0", TestPublic);

    [Theory]
    [InlineData("changed", "2.5.0", Signature, TestPublic, "2.4.0", Reason.Invalid)]
    [InlineData("new", "2.6.0", Signature, TestPublic, "2.4.0", Reason.Invalid)]
    [InlineData("new", "2.5.0", "", TestPublic, "2.4.0", Reason.Invalid)]
    [InlineData("new", "2.5.0", "not base64", TestPublic, "2.4.0", Reason.Invalid)]
    [InlineData("new", "2.5.0", Signature, UpdateSignature.PublicKey, "2.4.0", Reason.Invalid)]
    [InlineData("new", "2.5.0", Signature, TestPublic, "2.5.0", Reason.NotNewer)]
    [InlineData("new", "2.5.0", Signature, TestPublic, "3.0.0", Reason.NotNewer)]
    [InlineData("new", "2.5.0; rm", Signature, TestPublic, "2.4.0", Reason.BadVersion)]
    [InlineData("new", "2.5.0\n", Signature, TestPublic, "2.4.0", Reason.BadVersion)]
    [InlineData("new", "2.5.0", Signature, "", "2.4.0", Reason.NoKey)]
    public void RefusesEverythingElse(string file, string version, string signature, string publicHalf, string installed, Reason why) =>
        Assert.Equal(why, Assert.Throws<UpdateRefusedException>(() => UpdateSignature.Verify(Package(file), version, signature, installed, publicHalf)).Why);

    [Fact]
    public void EveryChangedByteIsNoticed()
    {
        var path = Package("new");
        var good = Convert.FromBase64String(Signature);
        Assert.All(Enumerable.Range(0, 64), i =>
        {
            var bad = (byte[])good.Clone();
            bad[i] ^= 1;
            Assert.Throws<UpdateRefusedException>(() => UpdateSignature.Verify(path, "2.5.0", Convert.ToBase64String(bad), "2.4.0", TestPublic));
        });
    }

    /// <summary>RFC 8032, section 7.1: tests 1 to 3.</summary>
    [Theory]
    [InlineData("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a", "",
        "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b")]
    [InlineData("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c", "72",
        "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00")]
    [InlineData("fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025", "af82",
        "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a")]
    public void StandardVectors(string publicHalf, string message, string signature) =>
        Assert.True(Ed25519.Verify(Convert.FromHexString(publicHalf), Convert.FromHexString(message), Convert.FromHexString(signature)));

    [Fact]
    public void ReleaseNeedsAnInstallerForThisSystem()
    {
        static JsonValue Release(params string[] names) => JsonValue.Obj(("tag_name", "v2.8.0"), ("body", "Text\r\n- One\n* Two\n-no"),
            ("assets", names.Select(n => JsonValue.Obj(("name", n), ("browser_download_url", "https://github.com/o/r/" + n))).ToArray()));
        var exe = OperatingSystem.IsLinux() ? "Bubble-Zip-2.8.0-amd64.deb" : "Bubble-Zip-2.8.0-x64.exe";
        var r = UpdateChecker.Release(Release("Bubble-Zip-2.8.0.pkg", exe + ".sig", exe), "2.7.4", "x64")!;
        Assert.Equal(("2.8.0", "https://github.com/o/r/" + exe, "https://github.com/o/r/" + exe + ".sig"), (r.Version, r.DownloadUrl, r.SignatureUrl));
        Assert.Equal(["One", "Two"], r.Notes);
        Assert.Null(UpdateChecker.Release(Release(exe), "2.7.4", "arm64"));
        Assert.Null(UpdateChecker.Release(Release("Bubble-Zip-2.8.0.pkg"), "2.7.4", "x64"));
        Assert.Null(UpdateChecker.Release(Release(exe), "2.8.0", "x64"));
        Assert.True(UpdateChecker.IsNewer("v2.10", "2.9.9"));
    }
}
