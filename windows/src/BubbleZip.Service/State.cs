using System.Text.Json;
using BubbleZip.Core;

namespace BubbleZip.Service;

// Shared with the service for Linux.

/// <summary>One setting of another program or of Windows that the service changed, and what it was.
/// Kinds: `startup` (Where = hive|list), `service` (Before = how it started), `task`, `proxy` (Where = the person's SID).</summary>
sealed record Change(string Kind, string Where, string Name, string? Before);

/// <summary>What the service remembers between starts of Windows.</summary>
sealed class ServiceState
{
    /// <summary>Protection was set up at least once.</summary>
    public bool Installed { get; set; }
    /// <summary>The wall and the engines must be up, also right after a restart.</summary>
    public bool On { get; set; }
    /// <summary>Settings of other programs the service changed; removing Bubble Zip puts them back.</summary>
    public List<Change> Changes { get; set; } = [];
    /// <summary>Open the app again: an update closed it.</summary>
    public bool ReopenApp { get; set; }

    public static ServiceState Load()
    {
        try { return JsonSerializer.Deserialize<ServiceState>(File.ReadAllBytes(Files.State)) ?? new(); }
        catch (FileNotFoundException) { return new(); }
        // A damaged file must not open the wall: it is taken down only by the person.
        catch (JsonException) { return new() { Installed = File.Exists(Files.Config), On = File.Exists(Files.Config) }; }
    }

    public void Save() => AtomicFile.Write(Files.State, JsonSerializer.SerializeToUtf8Bytes(this));
}
