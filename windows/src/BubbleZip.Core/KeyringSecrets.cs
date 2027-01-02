using System.Diagnostics;
using System.Security.Cryptography;

namespace BubbleZip.Core;

/// <summary>
/// The Linux counterpart of DPAPI. The file with the secrets is encrypted with AES-256-GCM; its key lies in the
/// keyring of the desktop (GNOME Keyring, KWallet), which opens when the person signs in. Nothing is ever
/// written unencrypted: without a keyring the app says so instead.
/// </summary>
static class KeyringSecrets
{
    static readonly byte[] Magic = "BZS1"u8.ToArray();
    static readonly Lock Gate = new();
    static byte[]? key;

    /// <summary>Asks the keyring; replaced in tests. Arguments and what goes in, then the exit code, output and errors.</summary>
    internal static Func<string[], string?, (int Code, string Output, string Error)?> Tool = Run;

    internal static void Forget() { lock (Gate) key = null; }

    /// <summary>Null when the tool is not installed or nobody answered the question of the keyring.</summary>
    static (int Code, string Output, string Error)? Run(string[] arguments, string? input)
    {
        try
        {
            using var p = Process.Start(new ProcessStartInfo("secret-tool", arguments) { UseShellExecute = false, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true })!;
            Task<string> output = p.StandardOutput.ReadToEndAsync(), error = p.StandardError.ReadToEndAsync();
            try { if (input is not null) p.StandardInput.Write(input); p.StandardInput.Close(); } catch (IOException) { } // it quit without reading
            if (!p.WaitForExit(120_000)) { p.Kill(entireProcessTree: true); return null; }
            return (p.ExitCode, output.Result, error.Result);
        }
        catch (System.ComponentModel.Win32Exception) { return null; }
    }

    static readonly string[] Entry = ["application", "bubble-zip", "kind", "master-key"];

    static byte[] Key(bool create)
    {
        lock (Gate)
        {
            if (key is not null) return key;
            var found = Tool(["lookup", .. Entry], null) ?? throw NoKeyring();
            if (Parse(found.Output) is { } stored) return key = stored;
            // No answer and no complaint: there is simply no key yet. A complaint means a locked or missing keyring.
            if (found.Error.Trim().Length > 0) throw NoKeyring();
            if (!create) throw new CryptographicException("the key is not in the keyring");
            var fresh = RandomNumberGenerator.GetBytes(32);
            if (Tool(["store", "--label=Bubble Zip", .. Entry], Convert.ToBase64String(fresh)) is not { Code: 0 }) throw NoKeyring();
            // Read back: a key that was not kept would lose the passwords at the next start.
            if (Tool(["lookup", .. Entry], null) is not { } again || Parse(again.Output) is not { } kept || !kept.SequenceEqual(fresh)) throw NoKeyring();
            return key = fresh;
        }
    }

    static byte[]? Parse(string text)
    {
        try { return Convert.FromBase64String(text.Trim()) is { Length: 32 } k ? k : null; } catch (FormatException) { return null; }
    }

    static CoreException NoKeyring() => new(L("The system keyring does not answer, and Bubble Zip keeps passwords only there. Unlock it (Passwords and Keys) or install gnome-keyring, then try again."));

    /// <param name="firstTime">There is no file yet, so a new key loses nothing.</param>
    public static byte[] Protect(byte[] data, bool firstTime)
    {
        var nonce = RandomNumberGenerator.GetBytes(12);
        var (sealed_, tag) = (new byte[data.Length], new byte[16]);
        using var aes = new AesGcm(Key(firstTime), 16);
        aes.Encrypt(nonce, data, sealed_, tag, Magic);
        return [.. Magic, .. nonce, .. tag, .. sealed_];
    }

    public static byte[] Unprotect(byte[] data)
    {
        if (data.Length < 32 || !data.AsSpan(0, 4).SequenceEqual(Magic)) throw new CryptographicException("unknown format");
        var plain = new byte[data.Length - 32];
        using var aes = new AesGcm(Key(create: false), 16);
        aes.Decrypt(data.AsSpan(4, 12), data.AsSpan(32), data.AsSpan(16, 16), plain, Magic);
        return plain;
    }
}
