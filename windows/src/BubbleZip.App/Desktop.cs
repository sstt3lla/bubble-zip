using System.Reflection;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Controls.Chrome;
using Avalonia.Input;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform.Storage;
using Avalonia.Styling;
using Avalonia.Threading;
using BubbleZip.Core;

namespace BubbleZip.App;

/// <summary>The windows of the app and what they need from Windows.</summary>
public static class Desktop
{
    static IClassicDesktopStyleApplicationLifetime? life;
    static Window? main, setup;
    static IDisposable? tray;
    static AppModel Model => Ui.Model;

    public static readonly Bitmap Logo = LoadLogo();
    static Bitmap LoadLogo()
    {
        using var s = Assembly.GetExecutingAssembly().GetManifestResourceStream("Logo.png")!;
        return new(s);
    }

    public static void Start(AppModel model, IClassicDesktopStyleApplicationLifetime lifetime)
    {
        life = lifetime;
        Attach(model);
        AppLog.Folder = model.Store.Folder;
        model.PickSavePath = PickSave;
        model.PickOpenPath = () => PickFile(L("Import from File…"), "*.json");
        model.IsActive = () => main?.IsActive == true || setup?.IsActive == true;
        model.OpenMainWindow = ShowMain;
        model.OpenSetupWindow = () => { SetupView.Restart(); ShowSetup(); };
        if (OperatingSystem.IsWindows())
        {
            if (!model.IsSandbox) model.RegisterAtLogin = LoginItem.Set;
            var icon = new Tray(model);
            tray = icon;
            model.Notifier = icon;
            SecretFieldsView.CopySecret = Clipboard.CopySecret;
            SecretFieldsView.HideFromCapture = (w, on) => { if (w.TryGetPlatformHandle()?.Handle is { } h) Win32.SetWindowDisplayAffinity(h, on ? Win32.ExcludeFromCapture : 0); };
        }
        else if (OperatingSystem.IsLinux())
        {
            if (!model.IsSandbox) model.RegisterAtLogin = LinuxDesktop.OpenAtLogin;
            var icon = new LinuxTray(model);
            tray = icon;
            model.Notifier = icon;
            SecretFieldsView.CopySecret = text => LinuxDesktop.Copy(Current?.Clipboard, text, secret: true);
        }
        ApplyTheme();
        model.Start();
        life.Exit += (_, _) => { tray?.Dispose(); model.Shutdown(); };
        if (model.Options.Background && model.Data.SetupCompleted) return;
        if (model.Options.SetupStep is { } step) { SetupView.Restart(step); ShowSetup(); }
        else if (!model.Data.SetupCompleted && !model.IsSandbox) ShowSetup();
        else ShowMain();
    }

    /// <summary>Also for pictures of the screens, which have no life of their own.</summary>
    public static void Attach(AppModel model)
    {
        Ui.Model = model;
        model.LanguageChanged += Rebuild;
    }

    // MARK: windows

    public static Window MainWindow() => Make("Bubble Zip", Th.WindowWidth, Th.WindowHeight, () =>
    {
        var shell = new Shell(RootView.Build(), () => main is null || main.IsVisible);
        shell.Follow(() => Model.ShowUpdateSheet, on => Model.ShowUpdateSheet = on, UpdateSheet.Build);
        shell.Follow(() => Model.ShowCompatibility, on => Model.ShowCompatibility = on, CompatibilityList.Sheet);
        return shell;
    });

    /// <summary>A question belongs to the window that is in front.</summary>
    public static Window SetupWindow() => Make(L("Setup Assistant"), Th.SetupWidth, Th.SetupHeight, () => new Shell(new SetupView().Build(), () => main is null || !main.IsVisible));

    static readonly Dictionary<Window, Func<Shell>> Contents = [];

    static Window Make(string title, double width, double height, Func<Shell> build)
    {
        Th.Dark = IsDark;
        var w = new Window
        {
            Title = title, Width = width, Height = height, CanResize = false, CanMaximize = false, ExtendClientAreaToDecorationsHint = true, ExtendClientAreaTitleBarHeightHint = Th.Titlebar,
            WindowStartupLocation = WindowStartupLocation.CenterScreen, Icon = new(Logo), Background = Th.Window,
        };
        // The strip holds our own buttons: no title in it, and nothing for a size that never changes.
        WindowDrawnDecorations.SetTitleBarDecorations(w, TitleBarDecorations.MinimizeButton | TitleBarDecorations.CloseButton);
        Contents[w] = build;
        w.Content = build();
        w.AddHandler(InputElement.PointerPressedEvent, (_, e) =>
        {
            // The top strip moves the window; the buttons in it have handled their own presses.
            if (e.GetPosition(w).Y <= Th.Titlebar && e.GetCurrentPoint(w).Properties.IsLeftButtonPressed && !e.Handled) w.BeginMoveDrag(e);
        });
        w.KeyDown += (_, e) => e.Handled = Key(w, e);
        w.Closed += (_, _) => Contents.Remove(w);
        return w;
    }

    static bool Key(Window w, KeyEventArgs e)
    {
        if (w.Content is not Shell shell) return false;
        if (e.Key == Avalonia.Input.Key.Escape) return shell.Escape();
        if (e.Key == Avalonia.Input.Key.Enter) return shell.Enter();
        if (w != main || e.KeyModifiers != KeyModifiers.Control) return false;
        switch (e.Key)
        {
            case >= Avalonia.Input.Key.D1 and <= Avalonia.Input.Key.D4: Model.SelectedTab = (AppTab)(e.Key - Avalonia.Input.Key.D1); return true;
            case Avalonia.Input.Key.P: _ = Model.TogglePause(); return true;
            case Avalonia.Input.Key.OemComma: Model.SelectedTab = AppTab.Settings; return true;
            case Avalonia.Input.Key.W: w.Close(); return true;
            default: return false;
        }
    }

    static void Front(Window w)
    {
        w.Show();
        if (w.WindowState == WindowState.Minimized) w.WindowState = WindowState.Normal;
        w.Activate();
        Model.Notify();
    }

    public static void ShowMain()
    {
        if (main is null)
        {
            var w = main = MainWindow();
            w.Closed += (_, _) => { main = null; WindowGone(); };
        }
        Front(main);
    }

    public static void ShowSetup()
    {
        if (setup is null)
        {
            var w = setup = SetupWindow();
            w.Closed += (_, _) => { setup = null; WindowGone(); };
        }
        Front(setup);
    }

    public static void SetupDone() { ShowMain(); setup?.Close(); }

    /// <summary>With the icon near the clock the app stays; without it there would be no way back to it.</summary>
    static void WindowGone()
    {
        Model.Notify();
        if (main is null && setup is null && (tray is null || !Model.Data.Settings.ShowInTray || (OperatingSystem.IsLinux() && !LinuxTray.Available()))) Quit();
    }

    /// <summary>Protection goes on without the app: it belongs to the service.</summary>
    public static void Quit() => life?.Shutdown();

    // MARK: theme and language

    static bool IsDark => Application.Current?.ActualThemeVariant == ThemeVariant.Dark;

    public static void ApplyTheme()
    {
        var dark = Model.Options.Dark ?? Model.Data.Settings.Theme switch { "dark" => true, "light" => false, _ => (bool?)null };
        Application.Current!.RequestedThemeVariant = dark switch { true => ThemeVariant.Dark, false => ThemeVariant.Light, _ => ThemeVariant.Default };
    }

    public static void ThemeChanged() { if (Th.Dark != IsDark) Rebuild(); }

    static void Rebuild()
    {
        Th.Dark = IsDark;
        // Later: the picker that asked for it is still at work.
        Dispatcher.UIThread.Post(() =>
        {
            foreach (var (w, build) in Contents.ToList()) { w.Background = Th.Window; w.Content = build(); }
            if (setup is not null) setup.Title = L("Setup Assistant");
        });
    }

    // MARK: sheets and files

    static Window? Current => Contents.Keys.FirstOrDefault(w => w.IsActive) ?? main ?? setup ?? Contents.Keys.FirstOrDefault();

    public static void Sheet(Func<Action, Control> build, double width = Th.SheetWidth) => (Current?.Content as Shell)?.Show(build, width);

    public static async Task<string?> PickFile(string title, params string[] patterns)
    {
        if (Current is not { } w) return null;
        var files = await w.StorageProvider.OpenFilePickerAsync(new() { Title = title, FileTypeFilter = patterns.Length == 0 ? null : [new FilePickerFileType(title) { Patterns = patterns }] });
        return files.Count > 0 ? files[0].TryGetLocalPath() : null;
    }

    static async Task<string?> PickSave(string name)
    {
        if (Current is not { } w) return null;
        var file = await w.StorageProvider.SaveFilePickerAsync(new() { SuggestedFileName = string.Concat(name.Select(c => Path.GetInvalidFileNameChars().Contains(c) ? '-' : c)), DefaultExtension = "json" });
        return file?.TryGetLocalPath();
    }

    public static void Copy(string text)
    {
        if (OperatingSystem.IsWindows()) Clipboard.Copy(text, secret: false);
        else if (OperatingSystem.IsLinux()) LinuxDesktop.Copy(Current?.Clipboard, text, secret: false);
    }
}
