using System.Runtime.CompilerServices;
using BubbleZip.Core;

namespace BubbleZip.Tests;

/// <summary>These tests are about Windows, on whatever machine they run. Linux has its own in linux/tests.</summary>
static class TestedSystem
{
    [ModuleInitializer] internal static void Choose() => Os.IsLinux = false;
}
