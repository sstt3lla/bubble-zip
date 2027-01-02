using System.Security.Cryptography;

namespace BubbleZip.Core;

/// <summary>The password between the app and sing-box's own API. The config and the app must name the same one:
/// otherwise live data stays silent, and a working proxy looks dead.</summary>
public sealed class LiveDataSecret(ISecretStore store)
{
    public const string Name = "clash-api-secret";

    /// <summary>What the app calls the API with now.</summary>
    public string Current { get; private set; } = Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(32));

    /// <summary>The one from the store. On Linux the keyring may be locked or missing when the app opens and answer later:
    /// then this one is kept there, or the one kept before is taken. Throws while the store does not answer.</summary>
    public string Kept()
    {
        if (store.Get(Name) is { } kept) return Current = kept;
        store.Set(Name, Current);
        return Current;
    }
}
