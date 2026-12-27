using BubbleZip.Core;

namespace BubbleZip.App;

/// <summary>What the menu near the clock shows; `Act` is null for texts, `Items` makes a submenu.</summary>
public sealed record TrayItem(string Title, Action? Act = null, bool Checked = false, IReadOnlyList<TrayItem>? Items = null)
{
    public static readonly TrayItem Line = new("-");
}

/// <summary>The menu of the Mac's menu bar icon, item by item.</summary>
public static class TrayMenu
{
    public static List<TrayItem> Build(AppModel m)
    {
        var s = m.Status;
        var o = new List<TrayItem> { new($"Bubble Zip · {s.TagTitle}") };
        TrayItem Mode() => new(LF($"Mode: {m.Data.Mode.Title()}"), Items:
        [
            .. new[] { RoutingMode.Split, RoutingMode.Proxy, RoutingMode.Vpn }.Select(x => new TrayItem(x.Title(), () => m.RequestMode(x), Checked: m.Data.Mode == x && m.Data.Pause is null)),
            TrayItem.Line, new(L("Turn Protection Off…"), () => { m.OpenMainWindow?.Invoke(); m.ConfirmTurnOff(); }),
        ]);
        TrayItem Pause(PauseDuration d) => new(d.MenuTitle(), () => _ = m.Pause(d));
        void ModeAndPause()
        {
            o.Add(TrayItem.Line);
            o.Add(Mode());
            if (m.CanPause) o.Add(new(L("Pause Protection"), Items: [Pause(PauseDuration.Minutes15), Pause(PauseDuration.Hour1), Pause(PauseDuration.UntilRestart), TrayItem.Line, Pause(PauseDuration.UntilResume)]));
        }
        switch (s.Kind)
        {
            case StatusKind.Paused:
                o.Add(new(s.Pause switch
                {
                    { Kind: PauseKind.Until, Until: { } until } => LF($"Resumes automatically at {AppModel.Time(until)}"),
                    { Kind: PauseKind.UntilRestart } => L("Resumes after a restart"), _ => L("Paused until you resume"),
                }));
                o.Add(TrayItem.Line);
                o.Add(new(L("Resume Protection"), () => _ = m.Resume()));
                break;
            case StatusKind.NoConnection:
                o.Add(new(s.Reason.Trim('.')));
                if (m.Alternative is { } a) o.Add(new(a.Title, () => _ = m.Perform(a.Act, a.Proxy)));
                ModeAndPause();
                break;
            case StatusKind.Off: o.Add(TrayItem.Line); o.Add(new(L("Turn On Protection"), () => _ = m.TurnOn())); break;
            case StatusKind.NotInstalled: o.Add(TrayItem.Line); o.Add(new(L("Set Up Bubble Zip…"), () => m.OpenSetupWindow?.Invoke())); break;
            default: ModeAndPause(); break;
        }
        o.Add(TrayItem.Line);
        o.Add(new(L("Open Bubble Zip…"), () => m.OpenMainWindow?.Invoke()));
        if (s.Kind == StatusKind.Connected) o.Add(new(L("Check for Updates…"), () => { m.OpenMainWindow?.Invoke(); _ = m.CheckForUpdates(userInitiated: true); }));
        o.Add(TrayItem.Line);
        o.Add(new(L("Quit Bubble Zip"), Desktop.Quit));
        return o;
    }
}
