using System.Text.Json;
using BubbleZip.Core;

namespace BubbleZip.App;

/// <summary>The app's side of the agent API (MCP). Only safe data leaves through it;
/// `AgentService` builds the answers and removes secrets.</summary>
public sealed partial class AppModel : IAgentHost
{
    public List<AgentActivity> AgentActivity { get; private set; } = [];
    /// <summary>The latest protection change an agent asked for (shown on Home).</summary>
    AgentChangeRequest? agentRequest;
    CancellationTokenSource? agentServer;

    AppData IAgentHost.AgentData => Data;
    AgentPermission IAgentHost.AgentPermission => Data.Settings.AgentPermission;
    AgentChangeRequest? IAgentHost.AgentChangeRequest => agentRequest;

    AgentStatusInfo IAgentHost.AgentStatus() => new(Status.Kind switch
    {
        StatusKind.Connected => "connected", StatusKind.Connecting => "connecting", StatusKind.Paused => "paused",
        StatusKind.NoConnection => "no_connection", StatusKind.Off => "off", _ => "not_installed",
    }, HeaderTitle, HeaderSubtitle, [.. Issues.Select(i => (i.Title, i.Message))], Snapshot.Installed, Snapshot.Running, Snapshot.WallUp, AppVersion, IsSandbox);

    public int? AgentLatency(string key) => LatencyOf(key) is { Kind: LatencyKind.Value } l ? l.Ms : null;
    string? IAgentHost.AgentCurrentServer() => CurrentVpnServer;
    TrafficSnapshot IAgentHost.AgentTraffic() => Traffic;
    Task<IReadOnlyList<LiveConnection>> IAgentHost.AgentLiveConnections() => Engine.LiveConnections();
    Task<IReadOnlyList<string>> IAgentHost.AgentLog(int lines) => Engine.Log(lines);
    Redactor IAgentHost.AgentRedactor() => Redactor.Make(Data, Secrets);

    Task IAgentHost.AgentApplyRouting(RoutingSettings routing, string tool, string summary)
    {
        RecordAgent(new(tool, summary, DataStore.Copy(Data).Routing));
        Edit(d => d.Routing = routing);
        return Task.CompletedTask;
    }

    // MARK: change requests (agents ask, the user decides)

    Task<AgentChangeRequest> IAgentHost.AgentRequestChange(AgentChangeRequest request)
    {
        if (PendingAgentRequest is { } old) RecordAgent(new("request_change", LF($"Replaced by a newer request: {old.Title}")));
        agentRequest = request;
        Notifier?.AgentAsks(request.Title, request.Reason);
        Notify();
        return Task.FromResult(request);
    }

    /// <summary>The request waiting on Home, if any (expired ones disappear).</summary>
    public AgentChangeRequest? PendingAgentRequest => agentRequest is { State: AgentRequestState.Pending, IsExpired: false } r ? r : null;

    /// <summary>Approve or Decline on Home. Only here does protection change.</summary>
    public async Task AnswerAgentRequest(bool approve)
    {
        if (PendingAgentRequest is not { } r) return;
        if (!approve)
        {
            agentRequest = r with { State = AgentRequestState.Declined };
            RecordAgent(new("request_change", LF($"You declined: {r.Title}")));
            return;
        }
        agentRequest = r with { State = AgentRequestState.Approved };
        LastError = null;
        switch (r.Action)
        {
            case AgentAction.SetMode when r.Mode is { } m:
                RequestMode(m);
                if (modeWorker is { } work) await work;
                break;
            case AgentAction.Pause when r.Duration is { } d: await Pause(d); break;
            case AgentAction.Resume: await Resume(); break;
            case AgentAction.UseProxy when r.ProxyId is { } id: UseProxy(id); break;
            case AgentAction.UseVpn when r.SubscriptionId is { } id: UseVpn(id); break;
            case AgentAction.SelectServer when r.SubscriptionId is { } id && r.ServerId is { } s:
                await SelectServer(s is "automatic" or "cleanest" ? null : s, s == "cleanest", id);
                break;
        }
        if (LastError is { } e) agentRequest = agentRequest with { State = AgentRequestState.Failed, Error = e };
        RecordAgent(new("request_change", LastError is null ? LF($"You approved: {r.Title}") : LF($"Failed: {r.Title}")));
    }

    async Task<int?> IAgentHost.AgentTestProxy(Guid id)
    {
        await TestProxy(id, quiet: true);
        return AgentLatency(id.ToString());
    }

    void IAgentHost.AgentRecord(string tool, string summary) => RecordAgent(new(tool, summary));

    // MARK: activity

    string AgentActivityFile => Path.Combine(Store.Folder, "agent-activity.json");

    void LoadAgentActivity()
    {
        try { if (File.Exists(AgentActivityFile)) AgentActivity = JsonSerializer.Deserialize<List<AgentActivity>>(File.ReadAllBytes(AgentActivityFile), DataStore.Options) ?? []; }
        catch (Exception e) when (e is IOException or JsonException) { }
    }

    void RecordAgent(AgentActivity entry)
    {
        AgentActivity.Insert(0, entry);
        if (AgentActivity.Count > 200) AgentActivity.RemoveRange(200, AgentActivity.Count - 200);
        SaveAgentActivity();
    }

    void SaveAgentActivity()
    {
        try { AtomicFile.Write(AgentActivityFile, JsonSerializer.SerializeToUtf8Bytes(AgentActivity, DataStore.Options)); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        Notify();
    }

    public void ClearAgentActivity() { AgentActivity.Clear(); SaveAgentActivity(); }

    /// <summary>Puts the rules back as they were before that agent change.</summary>
    public void UndoAgent(AgentActivity entry)
    {
        if (entry.RoutingBefore is not { } before) return;
        Edit(d => d.Routing = before);
        entry.Undone = true;
        RecordAgent(new("undo", LF($"You undid: {entry.Summary}")));
    }

    // MARK: channel

    public void SyncAgentServer()
    {
        agentServer?.Cancel();
        agentServer = null;
        if (!Data.Settings.AgentsAllowed) return;
        agentServer = CancellationTokenSource.CreateLinkedTokenSource(life.Token);
        var service = new AgentService(this);
        _ = AgentChannel.Serve(AgentChannel.Name(Store.Folder), request =>
        {
            // The answers are built on the thread of the window.
            if (ui is null) return service.Handle(request);
            var done = new TaskCompletionSource<JsonValue>(TaskCreationOptions.RunContinuationsAsynchronously);
            ui.Post(async _ =>
            {
                try { done.SetResult(await service.Handle(request)); }
                catch (Exception e) { AppLog.Write(e); done.SetException(e); }
            }, null);
            return done.Task;
        }, agentServer.Token);
    }

    /// <summary>The program that starts the MCP server, for the agent's settings.</summary>
    public static string McpCommandPath => Path.Combine(AppContext.BaseDirectory, OperatingSystem.IsWindows() ? "bubblezip-mcp.exe" : "bubblezip-mcp");
}
