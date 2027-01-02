using System.Globalization;
using System.Numerics;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace BubbleZip.Core;

public sealed record ReleaseInfo(string Version, IReadOnlyList<string> Notes, string? DownloadUrl, string? SignatureUrl);

/// <summary>Reads GitHub's description of the latest release. Both systems share one release and one version.</summary>
public static class UpdateChecker
{
    public static string LatestUrl(string repository) => $"https://api.github.com/repos/{repository}/releases/latest";

    /// <summary>From the file VERSION in the root of the repository.</summary>
    public static readonly string CurrentVersion = typeof(UpdateChecker).Assembly.GetName().Version!.ToString(3);

    public static bool IsNewer(string candidate, string current)
    {
        static int[] Parts(string v) => v.Trim('v', 'V', ' ').Split('.').Select(p => int.TryParse(p, out var n) ? n : 0).ToArray();
        int[] a = Parts(candidate), b = Parts(current);
        for (var i = 0; i < Math.Max(a.Length, b.Length); i++)
        {
            int x = i < a.Length ? a[i] : 0, y = i < b.Length ? b[i] : 0;
            if (x != y) return x > y;
        }
        return false;
    }

    /// <summary>Release notes: list items of the release body, at most five. The part under "Что нового" or "What's new", by
    /// language; a body without such a part is read whole.</summary>
    public static List<string> Notes(string body, AppLanguage? language = null)
    {
        var lines = body.Split('\n', '\r').Select(l => l.Trim()).ToList();
        var start = lines.FindIndex(l => IsHeading(l, language ?? Localizer.Language));
        return (start < 0 ? lines : lines.Skip(start + 1).TakeWhile(l => !l.StartsWith('#')))
            .Where(l => l.Length > 2 && l[0] is '-' or '*' or '•' && l[1] == ' ').Select(l => l[2..]).Take(5).ToList();
    }

    static bool IsHeading(string line, AppLanguage language) => line.StartsWith('#')
        && line.TrimStart('#', ' ').Replace('’', '\'').StartsWith(language == AppLanguage.Ru ? "Что нового" : "What's new", StringComparison.OrdinalIgnoreCase);

    /// <summary>The notes the app carries, or nothing when they are about another version.</summary>
    public static List<string> NotesOfInstalled(string version, string text, AppLanguage? language = null) =>
        text.Split('\n', '\r').Any(l => IsHeading(l.Trim(), language ?? Localizer.Language) && l.Trim().EndsWith(" " + version, StringComparison.Ordinal)) ? Notes(text, language) : [];

    /// <summary>Whether this start is the first one after an update. Versions before 2.7.8 did not write down which one ran,
    /// so without it a finished setup tells an old user from a new one.</summary>
    public static bool WasUpdated(string? last, string current, bool setupCompleted) => last is null ? setupCompleted : IsNewer(current, last);

    /// <summary>The release GitHub describes, or null when it is not newer or has no installer for this processor yet.</summary>
    public static ReleaseInfo? Release(JsonValue json, string currentVersion, string architecture)
    {
        if (json["tag_name"]?.Str is not { } tag || !IsNewer(tag, currentVersion)) return null;
        var version = tag.Trim('v', 'V');
        string? Asset(string name) => json["assets"]?.Items?
            .FirstOrDefault(a => string.Equals(a["name"]?.Str, name, StringComparison.OrdinalIgnoreCase))?["browser_download_url"]?.Str;
        var installer = InstallerName(version, architecture);
        // A release published for the Mac alone is no update for Windows.
        return Asset(installer) is { } url ? new(version, Notes(json["body"]?.Str ?? ""), url, Asset(installer + ".sig")) : null;
    }

    /// <summary>`Bubble-Zip-2.8.0-x64.exe`; architecture is `x64` or `arm64`.</summary>
    public static string InstallerName(string version, string architecture) => InstallerName(version, architecture, OperatingSystem.IsLinux());

    /// <summary>Debian calls the same processors amd64 and arm64.</summary>
    internal static string InstallerName(string version, string architecture, bool linux) =>
        linux ? $"Bubble-Zip-{version}-{(architecture == "x64" ? "amd64" : architecture)}.deb" : $"Bubble-Zip-{version}-{architecture}.exe";
}

public sealed class UpdateRefusedException(UpdateRefusedException.Reason why, string installed = "") : CoreException(why switch
{
    Reason.NoKey => L("This build has no update key, so it cannot check updates."),
    Reason.Invalid => L("The downloaded update is not signed by Bubble Zip. Nothing was installed."),
    Reason.BadVersion => L("The update has an unusual version number."),
    _ => LF($"Version {installed} is already installed."),
})
{
    public enum Reason { NoKey, Invalid, BadVersion, NotNewer }
    public Reason Why { get; } = why;
}

/// <summary>
/// Proves that a downloaded installer was built by this project's release workflow: the same
/// Ed25519 key and the same signed text as on the Mac. The app checks it before anything else,
/// and the service checks it again on its own copy.
/// </summary>
public static partial class UpdateSignature
{
    public const string PublicKey = "CisbTa2LkhO0m4Q5a3CMnfTuWnq5X09CcZzcs8OXz/A=";

    /// <summary>The version is a part of what is signed, so an old package cannot pass for a new one.</summary>
    public static byte[] Message(string version, string sha256) =>
        Encoding.UTF8.GetBytes($"bubblezip-update\n{version}\n{sha256.ToLowerInvariant()}\n");

    public static string Sha256(string path)
    {
        using var file = File.OpenRead(path);
        return Convert.ToHexStringLower(SHA256.HashData(file));
    }

    [GeneratedRegex(@"\A[0-9]{1,5}(\.[0-9]{1,5}){1,3}\z")]
    private static partial Regex VersionPattern();

    static byte[]? Base64(string text)
    {
        try { return Convert.FromBase64String(text.Trim()); } catch (FormatException) { return null; }
    }

    /// <summary>Throws unless `signature` (base64) covers this file and version, and the version is newer than `installed`.</summary>
    public static void Verify(string path, string version, string signature, string installed, string publicKey = PublicKey)
    {
        if (!VersionPattern().IsMatch(version)) throw new UpdateRefusedException(UpdateRefusedException.Reason.BadVersion);
        if (Base64(publicKey) is not { Length: 32 } key) throw new UpdateRefusedException(UpdateRefusedException.Reason.NoKey);
        if (Base64(signature) is not { } sig || !Ed25519.Verify(key, Message(version, Sha256(path)), sig))
            throw new UpdateRefusedException(UpdateRefusedException.Reason.Invalid);
        if (!UpdateChecker.IsNewer(version, installed)) throw new UpdateRefusedException(UpdateRefusedException.Reason.NotNewer, installed);
    }
}

/// <summary>
/// Ed25519 verification (RFC 8032, section 5.1.7), which .NET does not have. It handles public data
/// only (a key, a signature, a file's hash), so it needs no constant-time arithmetic. It cannot sign.
/// </summary>
static class Ed25519
{
    static readonly BigInteger P = BigInteger.Pow(2, 255) - 19;
    static readonly BigInteger Order = BigInteger.Pow(2, 252) + BigInteger.Parse("27742317777372353535851937790883648493", CultureInfo.InvariantCulture);
    static readonly BigInteger D = Mod(-121665 * Inverse(121666));
    static readonly BigInteger RootOfMinusOne = BigInteger.ModPow(2, (P - 1) / 4, P);

    /// <summary>Extended coordinates: x = X/Z, y = Y/Z, T = XY/Z.</summary>
    readonly record struct Point(BigInteger X, BigInteger Y, BigInteger Z, BigInteger T);

    static readonly Point Zero = new(0, 1, 1, 0);
    static readonly Point Base = Decode(Convert.FromHexString("5866666666666666666666666666666666666666666666666666666666666666"))!.Value;

    static BigInteger Mod(BigInteger a) => BigInteger.Remainder(a, P) is var r && r.Sign < 0 ? r + P : r;
    static BigInteger Inverse(BigInteger a) => BigInteger.ModPow(a, P - 2, P);
    static BigInteger Number(ReadOnlySpan<byte> b) => new(b, isUnsigned: true, isBigEndian: false);

    static Point Add(Point p, Point q)
    {
        BigInteger a = Mod((p.Y - p.X) * (q.Y - q.X)), b = Mod((p.Y + p.X) * (q.Y + q.X)), c = Mod(2 * p.T * q.T * D), d = Mod(2 * p.Z * q.Z);
        BigInteger e = b - a, f = d - c, g = d + c, h = b + a;
        return new(Mod(e * f), Mod(g * h), Mod(f * g), Mod(e * h));
    }

    static Point Multiply(BigInteger n, Point p)
    {
        var r = Zero;
        for (; n > 0; n >>= 1)
        {
            if (!n.IsEven) r = Add(r, p);
            p = Add(p, p);
        }
        return r;
    }

    static Point? Decode(ReadOnlySpan<byte> bytes)
    {
        Span<byte> b = stackalloc byte[32];
        bytes.CopyTo(b);
        var odd = (b[31] & 0x80) != 0;
        b[31] &= 0x7f;
        var y = Number(b);
        if (y >= P) return null;
        var x2 = Mod((y * y - 1) * Inverse(Mod(D * y * y + 1)));
        var x = BigInteger.ModPow(x2, (P + 3) / 8, P);
        if (Mod(x * x) != x2) x = Mod(x * RootOfMinusOne);
        if (Mod(x * x) != x2 || (x.IsZero && odd)) return null;
        if (x.IsEven == odd) x = P - x;
        return new(x, y, 1, Mod(x * y));
    }

    public static bool Verify(byte[] publicKey, byte[] message, byte[] signature)
    {
        if (publicKey.Length != 32 || signature.Length != 64) return false;
        if (Decode(publicKey) is not { } key || Decode(signature.AsSpan(0, 32)) is not { } r) return false;
        var s = Number(signature.AsSpan(32));
        if (s >= Order) return false;
        var k = Number(SHA512.HashData([.. signature[..32], .. publicKey, .. message])) % Order;
        Point left = Multiply(s, Base), right = Add(r, Multiply(k, key));
        return Mod(left.X * right.Z) == Mod(right.X * left.Z) && Mod(left.Y * right.Z) == Mod(right.Y * left.Z);
    }
}
