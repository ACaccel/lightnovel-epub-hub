using System;
using System.Windows.Forms;
using Microsoft.Win32;

namespace LightNovelHub;

/// <summary>
/// The per-user Run entry that starts the app in the tray at login, so
/// follow checks and auto-downloads run without opening the window. The
/// registry is the only record, which keeps the setting true to what
/// Windows (and its Startup apps page) will actually do.
/// </summary>
internal static class StartAtLogin
{
    internal const string BackgroundArg = "--background";
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string ValueName = "lightnovel-epub-hub";

    private static string Command => $"\"{Application.ExecutablePath}\" {BackgroundArg}";

    /// <summary>True when the entry starts this copy; an entry left by a
    /// copy in another folder does not count.</summary>
    public static bool IsEnabled()
    {
        using var key = Registry.CurrentUser.OpenSubKey(RunKey);
        return string.Equals(key?.GetValue(ValueName) as string, Command, StringComparison.OrdinalIgnoreCase);
    }

    public static void Set(bool enabled)
    {
        using var key = Registry.CurrentUser.CreateSubKey(RunKey);
        if (enabled)
        {
            key.SetValue(ValueName, Command);
        }
        else if (IsEnabled())
        {
            key.DeleteValue(ValueName, false);
        }
    }
}
