using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using Microsoft.Win32;

namespace BubbleZip.App;

[SupportedOSPlatform("windows")]
static partial class Win32
{
    public const uint ExcludeFromCapture = 0x11;
    [LibraryImport("user32")] [return: MarshalAs(UnmanagedType.Bool)] public static partial bool SetWindowDisplayAffinity(nint window, uint affinity);

    // MARK: clipboard
    [LibraryImport("user32")] [return: MarshalAs(UnmanagedType.Bool)] public static partial bool OpenClipboard(nint owner);
    [LibraryImport("user32")] [return: MarshalAs(UnmanagedType.Bool)] public static partial bool CloseClipboard();
    [LibraryImport("user32")] [return: MarshalAs(UnmanagedType.Bool)] public static partial bool EmptyClipboard();
    [LibraryImport("user32")] public static partial nint SetClipboardData(uint format, nint memory);
    [LibraryImport("user32")] public static partial uint GetClipboardSequenceNumber();
    [LibraryImport("user32", EntryPoint = "RegisterClipboardFormatW", StringMarshalling = StringMarshalling.Utf16)] public static partial uint RegisterClipboardFormat(string name);
    [LibraryImport("kernel32")] public static partial nint GlobalAlloc(uint flags, nuint size);
    [LibraryImport("kernel32")] public static partial nint GlobalLock(nint memory);
    [LibraryImport("kernel32")] [return: MarshalAs(UnmanagedType.Bool)] public static partial bool GlobalUnlock(nint memory);
    [LibraryImport("kernel32")] public static partial nint GlobalFree(nint memory);

    // MARK: windows and menus
    public delegate nint WindowProc(nint window, uint message, nint w, nint l);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct WindowClass
    {
        public int Size; public uint Style; public nint Procedure; public int ClassExtra, WindowExtra; public nint Instance, Icon, Cursor, Background, MenuName;
        [MarshalAs(UnmanagedType.LPWStr)] public string ClassName; public nint SmallIcon;
    }

    [DllImport("user32", EntryPoint = "RegisterClassExW", CharSet = CharSet.Unicode, SetLastError = true)] public static extern ushort RegisterClassEx(ref WindowClass c);
    [DllImport("user32", EntryPoint = "CreateWindowExW", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern nint CreateWindowEx(uint ex, string className, string? name, uint style, int x, int y, int w, int h, nint parent, nint menu, nint instance, nint param);
    [LibraryImport("user32", EntryPoint = "DefWindowProcW")] public static partial nint DefWindowProc(nint window, uint message, nint w, nint l);
    [LibraryImport("user32")] [return: MarshalAs(UnmanagedType.Bool)] public static partial bool DestroyWindow(nint window);
    [LibraryImport("user32", EntryPoint = "RegisterWindowMessageW", StringMarshalling = StringMarshalling.Utf16)] public static partial uint RegisterWindowMessage(string name);
    [LibraryImport("kernel32", EntryPoint = "GetModuleHandleW")] public static partial nint GetModuleHandle(nint name);

    [LibraryImport("user32")] public static partial nint CreatePopupMenu();
    [LibraryImport("user32")] [return: MarshalAs(UnmanagedType.Bool)] public static partial bool DestroyMenu(nint menu);
    [LibraryImport("user32", EntryPoint = "AppendMenuW", StringMarshalling = StringMarshalling.Utf16)] [return: MarshalAs(UnmanagedType.Bool)] public static partial bool AppendMenu(nint menu, uint flags, nuint id, string? text);
    [LibraryImport("user32")] public static partial uint TrackPopupMenuEx(nint menu, uint flags, int x, int y, nint window, nint area);
    [LibraryImport("user32")] [return: MarshalAs(UnmanagedType.Bool)] public static partial bool SetForegroundWindow(nint window);
    [LibraryImport("user32", EntryPoint = "PostMessageW")] [return: MarshalAs(UnmanagedType.Bool)] public static partial bool PostMessage(nint window, uint message, nint w, nint l);
    [StructLayout(LayoutKind.Sequential)] public struct Pixel { public int X, Y; }
    [LibraryImport("user32")] [return: MarshalAs(UnmanagedType.Bool)] public static partial bool GetCursorPos(out Pixel p);

    // MARK: icon near the clock
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct NotifyIconData
    {
        public int Size; public nint Window; public uint Id, Flags, CallbackMessage; public nint Icon;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Tip;
        public uint State, StateMask;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string Info;
        public uint Version;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string InfoTitle;
        public uint InfoFlags; public Guid Item; public nint BalloonIcon;
    }
    [DllImport("shell32", EntryPoint = "Shell_NotifyIconW", CharSet = CharSet.Unicode)] [return: MarshalAs(UnmanagedType.Bool)] public static extern bool NotifyIcon(uint message, ref NotifyIconData data);
    [LibraryImport("user32")] public static partial nint CreateIconFromResourceEx(byte[] bits, uint size, [MarshalAs(UnmanagedType.Bool)] bool icon, uint version, int w, int h, uint flags);
    [LibraryImport("user32")] [return: MarshalAs(UnmanagedType.Bool)] public static partial bool DestroyIcon(nint icon);
    [LibraryImport("user32")] public static partial int GetSystemMetrics(int index);

    // MARK: icons of programs
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct FileInfo
    {
        public nint Icon; public int Index; public uint Attributes;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string DisplayName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 80)] public string TypeName;
    }
    [DllImport("shell32", EntryPoint = "SHGetFileInfoW", CharSet = CharSet.Unicode)] public static extern nint SHGetFileInfo(string path, uint attributes, ref FileInfo info, int size, uint flags);
    [LibraryImport("user32")] public static partial nint GetDC(nint window);
    [LibraryImport("user32")] public static partial int ReleaseDC(nint window, nint dc);
    [LibraryImport("gdi32")] public static partial nint CreateCompatibleDC(nint dc);
    [LibraryImport("gdi32")] [return: MarshalAs(UnmanagedType.Bool)] public static partial bool DeleteDC(nint dc);
    [LibraryImport("gdi32")] public static partial nint SelectObject(nint dc, nint o);
    [LibraryImport("gdi32")] [return: MarshalAs(UnmanagedType.Bool)] public static partial bool DeleteObject(nint o);
    [StructLayout(LayoutKind.Sequential)] public struct BitmapHeader { public int Size, Width, Height; public short Planes, Bits; public int Compression, ImageSize, X, Y, Used, Important; }
    [LibraryImport("gdi32")] public static partial nint CreateDIBSection(nint dc, in BitmapHeader header, uint usage, out nint bits, nint section, uint offset);
    [LibraryImport("user32")] [return: MarshalAs(UnmanagedType.Bool)] public static partial bool DrawIconEx(nint dc, int x, int y, nint icon, int w, int h, uint step, nint brush, uint flags);
}

[SupportedOSPlatform("windows")]
static class LoginItem
{
    const string Key = @"Software\Microsoft\Windows\CurrentVersion\Run";

    public static void Set(bool on)
    {
        using var run = Registry.CurrentUser.CreateSubKey(Key);
        if (on) run.SetValue("Bubble Zip", $"\"{Environment.ProcessPath}\" --background"); else run.DeleteValue("Bubble Zip", throwOnMissingValue: false);
    }
}

[SupportedOSPlatform("windows")]
static class Clipboard
{
    const uint UnicodeText = 13;

    /// <summary>A secret stays out of the clipboard history and of the copy Windows keeps in the cloud, and is gone after 30 seconds.</summary>
    public static async void CopySecret(string text)
    {
        if (!Copy(text, secret: true)) return;
        var mine = Win32.GetClipboardSequenceNumber();
        await Task.Delay(TimeSpan.FromSeconds(30));
        // Something else was copied since: it is not ours to clear.
        if (Win32.GetClipboardSequenceNumber() != mine || !Open()) return;
        Win32.EmptyClipboard();
        Win32.CloseClipboard();
    }

    /// <summary>Another program may hold the clipboard for a moment.</summary>
    static bool Open()
    {
        for (var i = 0; i < 10; i++) { if (Win32.OpenClipboard(0)) return true; Thread.Sleep(20); }
        return false;
    }

    public static bool Copy(string text, bool secret)
    {
        if (!Open()) return false;
        try
        {
            Win32.EmptyClipboard();
            if (secret)
            {
                Put(Win32.RegisterClipboardFormat("ExcludeClipboardContentFromMonitorProcessing"), new byte[4]);
                Put(Win32.RegisterClipboardFormat("CanIncludeInClipboardHistory"), new byte[4]);
                Put(Win32.RegisterClipboardFormat("CanUploadToCloudClipboard"), new byte[4]);
            }
            return Put(UnicodeText, System.Text.Encoding.Unicode.GetBytes(text + "\0"));
        }
        finally { Win32.CloseClipboard(); }
    }

    static bool Put(uint format, byte[] data)
    {
        var memory = Win32.GlobalAlloc(2 /* movable */, (nuint)data.Length);
        if (memory == 0) return false;
        Marshal.Copy(data, 0, Win32.GlobalLock(memory), data.Length);
        Win32.GlobalUnlock(memory);
        if (Win32.SetClipboardData(format, memory) != 0) return true;
        Win32.GlobalFree(memory);
        return false;
    }
}
