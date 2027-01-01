using System.Diagnostics;
using System.Globalization;

namespace BubbleZip.Core;

/// <summary>Which desktop the app runs on. Windows is the default everywhere else, the Mac with its tests included.</summary>
public static class Os
{
    /// <summary>Settable so that the tests of both systems run on any machine.</summary>
    public static bool IsLinux { get; internal set; } = OperatingSystem.IsLinux();

    public static char Slash => IsLinux ? '/' : '\\';
    public static string Exe(string name) => IsLinux ? name : name + ".exe";

    /// <summary>A Linux tool by its name, without a shell. Null when it is not installed or does not finish.</summary>
    public static (int Code, string Output, string Error)? Run(string tool, IEnumerable<string> arguments, string? input = null, int seconds = 20)
    {
        try
        {
            using var p = Process.Start(new ProcessStartInfo(tool, arguments)
            {
                UseShellExecute = false, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
                Environment = { ["LC_ALL"] = "C.UTF-8" },
            })!;
            Task<string> output = p.StandardOutput.ReadToEndAsync(), error = p.StandardError.ReadToEndAsync();
            try { if (input is not null) p.StandardInput.Write(input); p.StandardInput.Close(); } catch (IOException) { } // it quit without reading
            if (!p.WaitForExit(seconds * 1000)) { p.Kill(entireProcessTree: true); return null; }
            // A tool may leave a helper behind that keeps its output open: do not wait for that one.
            Task.WaitAll([output, error], 2000);
            static string Said(Task<string> t) => t.IsCompletedSuccessfully ? t.Result : "";
            return (p.ExitCode, Said(output), Said(error));
        }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { return null; }
    }

    /// <summary>`ru_RU.UTF-8` of the first variable that is set, as the system itself reads them.</summary>
    internal static string? Locale(params string[] names)
    {
        foreach (var name in names)
            if (Environment.GetEnvironmentVariable(name) is { Length: > 1 } v) return v.Split(':')[0].Split('.', '@')[0];
        return null;
    }

    internal static string? UiLocale => Locale("LC_ALL", "LC_MESSAGES", "LANG");

    /// <summary>The language of the interface: two letters.</summary>
    internal static string? UiLanguage => UiLocale?.Split('_')[0] is { Length: 2 } l ? l.ToLowerInvariant() : null;

    /// <summary>Settings → Region → Formats sets LC_TIME and its neighbours, not LANG.</summary>
    internal static string? Region => Locale("LC_ALL", "LC_TIME", "LANG")?.Split('_') is [_, { Length: 2 } r] ? r.ToUpperInvariant() : null;
}
