using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;

namespace BubbleZip.Core;

/// <summary>Windows did not give back what the app saved: a damaged file or another account's data.</summary>
public sealed class SecretsUnreadableException(Exception? inner = null) : CoreException(
    L("Bubble Zip could not read its saved passwords, so nothing was changed. Quit Bubble Zip and open it again. If this repeats, add your connections again.")
    + (inner is null ? "" : $" ({inner.GetType().Name})"));

/// <summary>The settings name a connection whose saved address, password or servers are gone.</summary>
public sealed class SecretMissingException(string name) : CoreException(
    LF($"The saved address or password of {name} is missing, so nothing was changed. Open Connections and enter it again."));

/// <summary>All secrets in one encrypted file. An unreadable file is reported and never overwritten.</summary>
public sealed class FileSecretStore(string path, Func<byte[], byte[]> protect, Func<byte[], byte[]> unprotect) : ISecretStore
{
    readonly Lock gate = new();
    Dictionary<string, string>? cache;

    /// <summary>Readable by this account only: DPAPI on Windows, a key in the keyring of the desktop on Linux.</summary>
    public static FileSecretStore ForCurrentUser(string path) => OperatingSystem.IsLinux() ? WithKeyring(path) : new(path, Dpapi.Protect, Dpapi.Unprotect);

    internal static FileSecretStore WithKeyring(string path) => new(path, data => KeyringSecrets.Protect(data, firstTime: !File.Exists(path)), KeyringSecrets.Unprotect);

    Dictionary<string, string> Load()
    {
        if (cache is not null) return cache;
        if (!File.Exists(path)) return cache = [];
        try
        {
            return cache = JsonSerializer.Deserialize<Dictionary<string, string>>(unprotect(File.ReadAllBytes(path)))
                ?? throw new SecretsUnreadableException();
        }
        catch (Exception e) when (e is CryptographicException or Win32Exception or JsonException or IOException or UnauthorizedAccessException)
        {
            throw new SecretsUnreadableException(e);
        }
    }

    void Save(Dictionary<string, string> next)
    {
        AtomicFile.Write(path, protect(JsonSerializer.SerializeToUtf8Bytes(next)));
        cache = next;
    }

    public string? Get(string key) { lock (gate) return Load().GetValueOrDefault(key); }

    public void Set(string key, string value)
    {
        lock (gate)
        {
            if (Load().TryGetValue(key, out var old) && old == value) return;
            Save(new(Load()) { [key] = value });
        }
    }

    public void Delete(string key)
    {
        lock (gate)
        {
            var next = new Dictionary<string, string>(Load());
            if (next.Remove(key)) Save(next);
        }
    }
}

public static class AtomicFile
{
    /// <summary>A power cut leaves the old file or the new one, never half of it.</summary>
    public static void Write(string path, byte[] data)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var temp = $"{path}.{Guid.NewGuid():N}.tmp";
        try
        {
            var options = new FileStreamOptions { Mode = FileMode.CreateNew, Access = FileAccess.Write };
            // For its owner only: settings and passwords are written here.
            if (!OperatingSystem.IsWindows()) options.UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite;
            using (var f = new FileStream(temp, options)) { f.Write(data); f.Flush(flushToDisk: true); }
            File.Move(temp, path, overwrite: true);
        }
        catch { File.Delete(temp); throw; }
    }
}

/// <summary>CryptProtectData for the current Windows account.</summary>
static class Dpapi
{
    static readonly byte[] Entropy = "BubbleZip.secrets.v1"u8.ToArray();
    const int UiForbidden = 1;

    [StructLayout(LayoutKind.Sequential)]
    struct Blob { public int Size; public IntPtr Data; }

    [DllImport("crypt32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool CryptProtectData(ref Blob input, string? description, ref Blob entropy, IntPtr reserved, IntPtr prompt, int flags, out Blob output);
    [DllImport("crypt32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool CryptUnprotectData(ref Blob input, IntPtr description, ref Blob entropy, IntPtr reserved, IntPtr prompt, int flags, out Blob output);
    [DllImport("kernel32.dll")]
    static extern IntPtr LocalFree(IntPtr memory);

    public static byte[] Protect(byte[] data) => Run(data, protect: true);
    public static byte[] Unprotect(byte[] data) => Run(data, protect: false);

    static byte[] Run(byte[] data, bool protect)
    {
        var input = GCHandle.Alloc(data, GCHandleType.Pinned);
        var entropy = GCHandle.Alloc(Entropy, GCHandleType.Pinned);
        try
        {
            var a = new Blob { Size = data.Length, Data = input.AddrOfPinnedObject() };
            var e = new Blob { Size = Entropy.Length, Data = entropy.AddrOfPinnedObject() };
            var ok = protect
                ? CryptProtectData(ref a, null, ref e, IntPtr.Zero, IntPtr.Zero, UiForbidden, out var result)
                : CryptUnprotectData(ref a, IntPtr.Zero, ref e, IntPtr.Zero, IntPtr.Zero, UiForbidden, out result);
            if (!ok) throw new Win32Exception(Marshal.GetLastPInvokeError());
            try
            {
                var bytes = new byte[result.Size];
                Marshal.Copy(result.Data, bytes, 0, bytes.Length);
                return bytes;
            }
            finally { LocalFree(result.Data); }
        }
        finally { input.Free(); entropy.Free(); }
    }
}
