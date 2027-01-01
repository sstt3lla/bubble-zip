using Avalonia;
using BubbleZip.Core;

namespace BubbleZip.App;

static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        var options = LaunchOptions.Parse(args);
        AppDomain.CurrentDomain.UnhandledException += (_, e) => { if (e.ExceptionObject is Exception x) AppLog.Write(x); };
        TaskScheduler.UnobservedTaskException += (_, e) => { AppLog.Write(e.Exception); e.SetObserved(); };
        // One copy for one set of data: the second only asks the first to show its window.
        using var single = SingleInstance.Take(options);
        if (single is null) return 0;
        App.Options = options;
        App.Single = single;
        return Build().StartWithClassicDesktopLifetime([], Avalonia.Controls.ShutdownMode.OnExplicitShutdown);
    }

    public static AppBuilder Build() => AppBuilder.Configure<App>().UsePlatformDetect();
}

/// <summary>Named by the data folder, so the sandbox and the real app run side by side.</summary>
sealed class SingleInstance : IDisposable
{
    readonly Mutex mutex;
    readonly EventWaitHandle show;
    RegisteredWaitHandle? waiting;
    LinuxInstance? linux;

    SingleInstance(Mutex mutex, EventWaitHandle show) => (this.mutex, this.show) = (mutex, show);

    public static SingleInstance? Take(LaunchOptions o)
    {
        var name = "Local\\BubbleZip-" + (o.Sandbox ? "sandbox" : "app") + (o.DataFolder is { } d ? "-" + Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(d)))[..12] : "");
        if (OperatingSystem.IsLinux())
            return LinuxInstance.Take(name.Replace("Local\\", "", StringComparison.Ordinal), o.DataFolder ?? (o.Sandbox ? DataStore.SandboxDirectory : DataStore.DefaultDirectory), !o.Background) is { } one
                ? new(new Mutex(), new(false, EventResetMode.AutoReset)) { linux = one } : null;
        if (!OperatingSystem.IsWindows()) return new(new Mutex(), new(false, EventResetMode.AutoReset));
        var show = new EventWaitHandle(false, EventResetMode.AutoReset, name + "-show");
        var mutex = new Mutex(false, name);
        bool mine;
        try { mine = mutex.WaitOne(0); } catch (AbandonedMutexException) { mine = true; }
        if (mine) return new(mutex, show);
        if (!o.Background) show.Set();
        mutex.Dispose();
        show.Dispose();
        return null;
    }

    public void OnShow(Action act)
    {
        if (linux is not null) linux.OnShow(act);
        else waiting = ThreadPool.RegisterWaitForSingleObject(show, (_, _) => act(), null, Timeout.Infinite, executeOnlyOnce: false);
    }
    public void Dispose() { linux?.Dispose(); waiting?.Unregister(null); show.Dispose(); mutex.Dispose(); }
}
