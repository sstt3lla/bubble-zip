namespace BubbleZip.Core;

/// <summary>Where passwords and keys live. They never go into state.json.</summary>
public interface ISecretStore
{
    string? Get(string key);
    void Set(string key, string value);
    void Delete(string key);
}

/// <summary>For tests, previews and the sandbox.</summary>
public sealed class MemorySecretStore : ISecretStore
{
    readonly Lock gate = new();
    readonly Dictionary<string, string> dict = [];

    public string? Get(string key) { lock (gate) return dict.GetValueOrDefault(key); }
    public void Set(string key, string value) { lock (gate) dict[key] = value; }
    public void Delete(string key) { lock (gate) dict.Remove(key); }
}
