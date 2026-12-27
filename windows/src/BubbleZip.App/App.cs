using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Styling;
using Avalonia.Threading;
using BubbleZip.Core;

namespace BubbleZip.App;

public sealed class App : Application
{
    internal static LaunchOptions Options = new();
    internal static SingleInstance? Single;

    public override void Initialize()
    {
        Name = "Bubble Zip";
        Styles.Add(new Avalonia.Themes.Fluent.FluentTheme());
        Styles.Add(new Style(x => x.OfType<TopLevel>()) { Setters = { new Setter(TopLevel.FontFamilyProperty, Th.Font), new Setter(TopLevel.FontSizeProperty, 13.0) } });
        ActualThemeVariantChanged += (_, _) => Desktop.ThemeChanged();
    }

    public override void OnFrameworkInitializationCompleted()
    {
        base.OnFrameworkInitializationCompleted();
        // Pictures and tests open the windows themselves.
        if (ApplicationLifetime is not IClassicDesktopStyleApplicationLifetime life) return;
        // One failed press must not close the window; a window that keeps failing is better closed than half alive.
        var failures = 0;
        Dispatcher.UIThread.UnhandledException += (_, e) => { AppLog.Write(e.Exception); e.Handled = ++failures < 20; };
        var model = new AppModel(Options);
        Desktop.Start(model, life);
        Single?.OnShow(() => Dispatcher.UIThread.Post(Desktop.ShowMain));
    }
}
