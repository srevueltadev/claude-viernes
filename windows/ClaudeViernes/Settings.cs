using Microsoft.Win32;

namespace ClaudeViernes;

/// The app's own preferences, in HKEY_CURRENT_USER\Software\ClaudeViernes.
public static class Settings
{
    public const string KeyPath = @"Software\ClaudeViernes";

    public static bool Get(string name, bool fallback)
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(KeyPath);
            return key?.GetValue(name) is int v ? v != 0 : fallback;
        }
        catch { return fallback; }
    }

    public static void Set(string name, bool value)
    {
        try
        {
            using var key = Registry.CurrentUser.CreateSubKey(KeyPath);
            key.SetValue(name, value ? 1 : 0, RegistryValueKind.DWord);
        }
        catch { }
    }

    public static string GetString(string name, string fallback)
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(KeyPath);
            return key?.GetValue(name) as string ?? fallback;
        }
        catch { return fallback; }
    }

    public static void SetString(string name, string value)
    {
        try
        {
            using var key = Registry.CurrentUser.CreateSubKey(KeyPath);
            key.SetValue(name, value, RegistryValueKind.String);
        }
        catch { }
    }
}
