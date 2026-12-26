using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.VisualTree;
using BubbleZip.Core;
using static BubbleZip.App.Parts;
using static BubbleZip.App.Ui;

namespace BubbleZip.App;

/// <summary>The content of a window with a place above it for sheets and questions.</summary>
public sealed class Shell : Panel
{
    readonly Panel layer = new();
    AppAlert? shownAlert;
    Control? alertView;

    public Shell(Control content, Func<bool> takesAlerts)
    {
        Children.Add(content);
        Children.Add(layer);
        this.Watch(() => takesAlerts() ? Model.Alert : null, (_, a) => ShowAlert(a));
    }

    /// <summary>The top sheet closes on Escape.</summary>
    public bool Escape()
    {
        if (Model.Alert is not null && alertView is not null) { Model.Alert = null; return true; }
        if (layer.Children.Count == 0 || layer.Children[^1].Tag is not Action close) return false;
        close();
        return true;
    }

    /// <summary>Enter presses the main button of the top sheet, or of the window when there is none.</summary>
    public bool Enter()
    {
        var top = layer.Children.Count > 0 ? layer.Children[^1] : Children[0];
        if (top.GetVisualDescendants().OfType<Tap>().LastOrDefault(t => t.IsMain && t.IsEffectivelyVisible) is not { IsEffectivelyEnabled: true } main) return false;
        main.RaiseEvent(new Avalonia.Interactivity.RoutedEventArgs(Button.ClickEvent));
        return true;
    }

    /// <summary>Keeps a sheet open while the model says so.</summary>
    public void Follow(Func<bool> get, Action<bool> put, Func<Action, Control> build, double width = Th.SheetWidth)
    {
        Action? close = null;
        this.Watch(get, (_, on) =>
        {
            if (on && close is null) Show(c => { close = c; return build(c); }, width, () => { close = null; if (get()) put(false); });
            else if (!on) close?.Invoke();
        });
    }

    /// <summary>Opens a sheet; `build` gets the action that closes it.</summary>
    public void Show(Func<Action, Control> build, double width = Th.SheetWidth, Action? closed = null)
    {
        Control view = null!;
        void Close()
        {
            if (!layer.Children.Remove(view)) return;
            closed?.Invoke();
        }
        view = Above(new Border { Width = width, Child = build(Close) }, Close);
        layer.Children.Add(view);
    }

    public static Shell? Of(Control c) => (TopLevel.GetTopLevel(c) as Window)?.Content as Shell;

    static Panel Above(Border card, Action close)
    {
        card.Background = Th.Raised;
        card.CornerRadius = new(12);
        card.BorderBrush = Th.Faded(Th.Label, .12);
        card.BorderThickness = new(1);
        card.ClipToBounds = true;
        card.Margin = new(16, Th.Titlebar + 8, 16, 16);
        card.VerticalAlignment = VerticalAlignment.Center;
        card.HorizontalAlignment = HorizontalAlignment.Center;
        KeyboardNavigation.SetTabNavigation(card, KeyboardNavigationMode.Cycle);
        // The shadow is outside the clip of the card.
        var shadow = new Border { CornerRadius = new(12), BoxShadow = BoxShadows.Parse("0 16 40 0 #40000000"), Margin = card.Margin, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center };
        card.SizeChanged += (_, e) => (shadow.Width, shadow.Height) = (e.NewSize.Width, e.NewSize.Height);
        return new Panel { Tag = close, Children = { new Border { Background = Th.Rgb(0, Th.Dark ? .45 : .22) }, shadow, card.Appear(.2, 8) } };
    }

    void ShowAlert(AppAlert? a)
    {
        if (ReferenceEquals(a, shownAlert)) return;
        if (alertView is not null) layer.Children.Remove(alertView);
        (shownAlert, alertView) = (a, null);
        if (a is null) return;
        void Done(bool yes) { Model.Alert = null; if (yes) a.OnConfirm?.Invoke(); }
        var main = Capsule(a.ConfirmTitle ?? L("OK"), () => Done(true), a.Destructive ? Kind.Destructive : Kind.Prominent, large: true);
        if (!a.Destructive) main.Default();
        var no = a.ConfirmTitle is null ? null : Capsule(L("Cancel"), () => Done(false), large: true);
        var card = new Border
        {
            Width = 380, Padding = new(24, 20),
            Child = V(16, V(8, Text(a.Title, 17, FontWeight.Bold, wrap: true), Text(a.Message, 13, color: Th.Label2, wrap: true)), H(8, no, main).Align(HorizontalAlignment.Right)),
        };
        alertView = Above(card, () => Done(false));
        layer.Children.Add(alertView);
        // Enter must not agree to something dangerous by habit.
        (a.Destructive ? no ?? main : main).AttachedToVisualTree += (s, _) => Avalonia.Threading.Dispatcher.UIThread.Post(() => ((Control)s!).Focus());
    }

    /// <summary>The common form of a sheet: title, text, scrolling content, buttons.</summary>
    public static Control Sheet(string title, string? message, Control content, params Control?[] buttons)
    {
        var g = new Grid { RowDefinitions = [new(GridLength.Auto), new(GridLength.Star), new(GridLength.Auto)] };
        var head = V(4, Text(title, 17, FontWeight.Bold, wrap: true), message is null ? null : Text(message, 12, color: Th.Label2, wrap: true)).Pad(24, 20, 24, 14);
        var body = new ScrollViewer { Content = content.Pad(24, 2, 24, 16), HorizontalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Disabled };
        var foot = new Border { Child = Row(8, buttons), Padding = new(24, 12), BorderBrush = Th.Separator, BorderThickness = new(0, 1, 0, 0) };
        Grid.SetRow(body, 1);
        Grid.SetRow(foot, 2);
        g.Children.AddRange([head, body, foot]);
        return g;
    }
}
