using System;
using System.IO;

namespace ClaudeViernes;

/// Where things live. The layout under ~/.claude/claudebar is the same as on the Mac.
public static class Paths
{
    static string Home => Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);

    /// Claude Code's folder: CLAUDE_CONFIG_DIR if set, else %USERPROFILE%\.claude.
    public static string Claude =>
        Environment.GetEnvironmentVariable("CLAUDE_CONFIG_DIR") is { Length: > 0 } d ? d : Path.Combine(Home, ".claude");

    public static string Bar => Path.Combine(Claude, "claudebar");
    public static string Sessions => Path.Combine(Bar, "sessions");
    public static string Meta => Path.Combine(Bar, "meta");
    public static string Status => Path.Combine(Bar, "status");
    public static string Events => Path.Combine(Bar, "events");
    public static string Settings => Path.Combine(Claude, "settings.json");

    /// ~/.claude.json, where Claude Code keeps the logged-in account.
    public static string ClaudeJson
    {
        get
        {
            var inConfig = Path.Combine(Claude, ".claude.json");
            return File.Exists(inConfig) ? inConfig : Path.Combine(Home, ".claude.json");
        }
    }

    /// Where Claude Viernes installs itself: %LOCALAPPDATA%\ClaudeViernes.
    public static string InstallDir =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "ClaudeViernes");

    public static string InstalledExe => Path.Combine(InstallDir, "ClaudeViernes.exe");
}
