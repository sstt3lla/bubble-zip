using BubbleZip.Core;

namespace BubbleZip.App;

/// <summary>What the window and the menu say about the protection.</summary>
public sealed partial class AppModel
{
    static string ServiceSilent => L("The Bubble Zip service does not answer. Restart the PC. If the internet stays closed, open “Bubble Zip - turn protection off” in the Start menu.");

    public ProtectionStatus Status
    {
        get
        {
            if (!Loaded) return Data.Mode == RoutingMode.Off ? ProtectionStatus.Off : ProtectionStatus.Connecting;
            if (!Snapshot.ServiceReady && Data.SetupCompleted)
                return Data.Mode == RoutingMode.Off ? ProtectionStatus.Off : ProtectionStatus.NoConnection(ServiceSilent);
            if (!Snapshot.Installed) return ProtectionStatus.NotInstalled;
            if (Data.Mode == RoutingMode.Off) return ProtectionStatus.Off;
            if (Transitioning) return ProtectionStatus.Connecting;
            if (!Snapshot.Running) return ProtectionStatus.NoConnection(L("The protection service stopped. The wall is up: nothing leaves around it."));
            if (Data.Pause is { } p) return ProtectionStatus.Paused(p);
            if (OutboundDown) return ProtectionStatus.NoConnection(LF($"{MainOutboundName} isn’t responding. Your real address stays hidden."));
            return ProtectionStatus.Connected(Data.Mode);
        }
    }

    public Mood Mood
    {
        get
        {
            static Mood Of(RoutingMode m) => m switch { RoutingMode.Proxy => Mood.Proxy, RoutingMode.Vpn => Mood.Vpn, _ => Mood.Split };
            return Status.Kind switch
            {
                StatusKind.Connected or StatusKind.Connecting => Of(Data.Mode),
                StatusKind.Paused => Mood.Paused,
                StatusKind.NoConnection => Mood.Error,
                _ => Mood.Neutral,
            };
        }
    }

    /// <summary>The connection the current mode depends on most.</summary>
    public RouteTarget MainRoute => Data.Mode switch
    {
        RoutingMode.Proxy => RouteTarget.Proxy,
        RoutingMode.Vpn => RouteTarget.Vpn,
        _ => Data.Routing.DefaultRoute is RouteTarget.Vpn or RouteTarget.Direct ? Data.Routing.DefaultRoute : RouteTarget.Proxy,
    };

    public string MainOutboundName => MainRoute switch
    {
        RouteTarget.Proxy => Data.ActiveProxy?.Name ?? L("The proxy"),
        RouteTarget.Vpn => Data.ActiveVpn?.Name ?? L("The VPN"),
        _ => L("The connection"),
    };

    public string HeaderTitle => Status.Kind switch
    {
        StatusKind.Connected => L("Connected"),
        StatusKind.Connecting => L("Connecting…"),
        StatusKind.Paused => L("Paused"),
        StatusKind.NoConnection => L("No Connection"),
        StatusKind.Off => L("Protection Off"),
        _ => L("Not Set Up"),
    };

    public string HeaderSubtitle
    {
        get
        {
            if (WallIsDown) return L("The wall is not up: traffic can go around the proxy and VPN.");
            var s = Status;
            switch (s.Kind)
            {
                case StatusKind.Connected when s.Mode == RoutingMode.Proxy:
                    return LF($"Everything goes through {Data.ActiveProxy?.Name ?? L("the proxy")}. The wall is up.");
                case StatusKind.Connected when s.Mode == RoutingMode.Vpn:
                    return LF($"Everything goes through {(Data.ActiveVpn?.Name ?? L("the VPN")) + (CurrentServerName is { } n ? " · " + n : "")}. The wall is up.");
                case StatusKind.Connected: return L("Traffic goes by your rules. The wall is up.");
                case StatusKind.Connecting: return L("Raising the wall and starting the connection.");
                case StatusKind.Paused:
                    return s.Pause!.Kind switch
                    {
                        PauseKind.Until => LF($"What goes through the proxy is closed until {Time(s.Pause.Until!.Value)}. VPN and Direct keep working."),
                        PauseKind.UntilRestart => L("What goes through the proxy is closed until the PC restarts. VPN and Direct keep working."),
                        _ => L("What goes through the proxy is closed until you resume. VPN and Direct keep working."),
                    };
                case StatusKind.NoConnection: return s.Reason;
                case StatusKind.Off: return L("All apps and sites see your real IP address. Choose a mode to turn protection on.");
                default: return L("Run Setup Assistant to install protection.");
            }
        }
    }

    public static string Time(DateTimeOffset d) => d.ToLocalTime().ToString("HH:mm");

    public string? CurrentServerName => Data.ActiveVpn is { } vpn
        ? vpn.Servers.FirstOrDefault(s => s.Id == ChosenVpnServerId)?.Name ?? vpn.AutomaticServers.FirstOrDefault()?.Name : null;

    // MARK: issues (Home)

    public List<Issue> Issues
    {
        get
        {
            var o = new List<Issue>();
            var status = Status;
            if (WallIsDown)
                o.Add(new("wall", IssueSeverity.Danger, L("The wall is not up"),
                    L("Windows does not hold Bubble Zip’s rules. Until you repair it, traffic can go around the proxy and VPN and show your real address."),
                    Snapshot.Running ? L("Repair") : L("Restart"), Snapshot.Running ? IssueAct.RepairLeak : IssueAct.RestartService, OffersTurnOff: true));
            if (Loaded && !Snapshot.ServiceReady)
                o.Add(new("silent", IssueSeverity.Danger, L("Bubble Zip’s service does not answer"),
                    L("It keeps the wall and the connection. Restart the PC; if that does not help, install Bubble Zip again over this one.")));
            // These say that the wall is up. Without it the notes above are what matters.
            else if (status.Kind == StatusKind.NoConnection && !WallIsDown)
            {
                if (!Snapshot.Running)
                    o.Add(new("service", IssueSeverity.Danger, L("No internet: protection stopped"),
                        L("The wall is up, so your real address is hidden, but sites don’t open. Press Restart. If it doesn’t help, turn protection off yourself."),
                        L("Restart"), IssueAct.RestartService, OffersTurnOff: true));
                else
                {
                    var alt = Alternative ?? (L("Open Connections"), IssueAct.ShowConnections, null);
                    o.Add(new("outbound", IssueSeverity.Danger, LF($"No internet: {MainOutboundName} isn’t responding"),
                        MainRoute == RouteTarget.Proxy
                            ? L("Most often the proxy is not paid for or its server is down. The wall is up and your real address is hidden. Switch to another connection or check with the provider.")
                            : L("The VPN servers don’t answer. The wall is up and your real address is hidden. Update the subscription or switch to another connection."),
                        alt.Title, alt.Act, alt.Proxy, OffersTurnOff: true));
                }
            }
            // Other VPNs, sing-box, system proxies, busy ports (from the compatibility check).
            o.AddRange(CompatibilityIssues);
            o.AddRange(IpScoreIssues);
            // Without the saved secrets the other checks fail too, so their cause goes first.
            if (LastError is { } error)
                o.Insert(SecretsFailed ? 0 : o.Count, new("error", SecretsFailed ? IssueSeverity.Danger : IssueSeverity.Warning,
                    SecretsFailed ? L("Saved passwords are not available") : L("The last action didn’t work"), error, L("Dismiss"), IssueAct.DismissError));
            return o.Where(i => !(i.CanDismiss && Data.Settings.DismissedNotes.Contains(i.Id))).ToList();
        }
    }

    public void DismissNote(string id)
    {
        // An address warning comes back with a new address, a note never does.
        if (id.StartsWith("ipscore-", StringComparison.Ordinal)) { DismissIpWarning(id["ipscore-".Length..]); return; }
        Edit(d => { if (!d.Settings.DismissedNotes.Contains(id)) d.Settings.DismissedNotes.Add(id); });
    }

    /// <summary>What to switch to when the main connection is down.</summary>
    public (string Title, IssueAct Act, Guid? Proxy)? Alternative
    {
        get
        {
            if (MainRoute != RouteTarget.Proxy) return null;
            if (Data.ActiveVpn is { SupportedServers.Count: > 0 } vpn) return (LF($"Use {vpn.Name}"), IssueAct.UseVpnMode, null);
            var p = Data.Proxies.FirstOrDefault(p => p.IsEnabled && p.Id != Data.ActiveProxyId
                && !(Latency.TryGetValue(p.Id.ToString(), out var l) && l.Kind == LatencyKind.Timeout) && !ScoreErrors.ContainsKey(ScoreTarget.Proxy(p.Id).Key));
            return p is null ? null : (LF($"Use {p.Name}"), IssueAct.UseProxy, p.Id);
        }
    }

    public async Task Perform(IssueAct act, Guid? proxy = null)
    {
        switch (act)
        {
            case IssueAct.UseVpnMode: await SetMode(RoutingMode.Vpn); break;
            case IssueAct.UseProxy: UseProxy(proxy!.Value); break;
            case IssueAct.RepairLeak: await Run("repair", Engine.RepairLeakProtection); break;
            case IssueAct.RestartService: await ApplyNow(startIfStopped: true); break;
            case IssueAct.DismissError: LastError = null; break;
            case IssueAct.TurnOff: ConfirmTurnOff(); break;
            case IssueAct.ReviewCompatibility: ShowCompatibility = true; break;
            case IssueAct.ShowConnections: SelectedTab = AppTab.Connections; break;
        }
        await Refresh();
    }
}
