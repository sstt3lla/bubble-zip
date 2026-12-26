using System.Text.Json.Serialization;

namespace BubbleZip.Core;

public enum AgentAction { SetMode, Pause, Resume, UseProxy, UseVpn, SelectServer }
public enum AgentRequestState { Pending, Approved, Declined, Expired, Replaced, Failed }

/// <summary>A change of protection an agent asked for. Only the person carries it out, with Approve on Home.</summary>
public sealed record AgentChangeRequest(AgentAction Action, string Title, string Reason)
{
    public Guid Id { get; init; } = Guid.NewGuid();
    public DateTimeOffset Date { get; init; } = DateTimeOffset.Now;
    public RoutingMode? Mode { get; init; }
    public PauseDuration? Duration { get; init; }
    public Guid? ProxyId { get; init; }
    public Guid? SubscriptionId { get; init; }
    public string? ServerId { get; init; }
    public AgentRequestState State { get; init; }
    public string? Error { get; init; }

    /// <summary>Requests left unanswered expire, so an old one is never approved by accident.</summary>
    public static readonly TimeSpan Lifetime = TimeSpan.FromMinutes(10);
    public bool IsExpired => State == AgentRequestState.Pending && DateTimeOffset.Now - Date > Lifetime;

    internal static readonly Dictionary<string, AgentAction> Names = new()
    {
        ["set_mode"] = AgentAction.SetMode, ["pause"] = AgentAction.Pause, ["resume"] = AgentAction.Resume,
        ["use_proxy"] = AgentAction.UseProxy, ["use_vpn"] = AgentAction.UseVpn, ["select_server"] = AgentAction.SelectServer,
    };

    internal (string, JsonValue?)[] Json =>
    [
        ("request_id", Id.ToString()), ("action", Names.First(w => w.Value == Action).Key), ("title", Title),
        ("status", (IsExpired ? AgentRequestState.Expired : State).Word()), ("asked_at", AgentService.Time(Date)), ("error", Error ?? JsonValue.Null),
    ];
}

/// <summary>One change an agent made, shown in Settings → AI Agents → Activity. RoutingBefore is for Undo.</summary>
public sealed record AgentActivity(string Tool, string Summary, RoutingSettings? RoutingBefore = null)
{
    public Guid Id { get; init; } = Guid.NewGuid();
    public DateTimeOffset Date { get; init; } = DateTimeOffset.Now;
    public bool Undone { get; set; }
    [JsonIgnore] public bool CanUndo => RoutingBefore is not null && !Undone;
}

public sealed record AgentStatusInfo(string Status, string Title, string Subtitle, IReadOnlyList<(string Title, string Message)> Issues,
    bool ServiceInstalled, bool ServiceRunning, bool LeakProtectionOn, string AppVersion, bool Sandbox);

/// <summary>The app side of the agent API. Every method returns or takes only data that is safe to share;
/// secrets never cross this boundary. Called on the thread of the window.</summary>
public interface IAgentHost
{
    AppData AgentData { get; }
    AgentPermission AgentPermission { get; }
    AgentChangeRequest? AgentChangeRequest { get; }
    AgentStatusInfo AgentStatus();
    int? AgentLatency(string key);
    string? AgentCurrentServer();
    TrafficSnapshot AgentTraffic();
    Task<IReadOnlyList<LiveConnection>> AgentLiveConnections();
    Task<IReadOnlyList<string>> AgentLog(int lines);
    Redactor AgentRedactor();
    /// <summary>Applies new rules and records the change (with the old rules for Undo).</summary>
    Task AgentApplyRouting(RoutingSettings routing, string tool, string summary);
    /// <summary>Shows the request to the person (Home banner and a notification). The agent never changes protection itself.</summary>
    Task<AgentChangeRequest> AgentRequestChange(AgentChangeRequest request);
    Task<int?> AgentTestProxy(Guid id);
    void AgentRecord(string tool, string summary);
}

public sealed class AgentException(string message) : Exception(message);
