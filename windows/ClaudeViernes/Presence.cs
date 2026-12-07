using System;
using System.Diagnostics;
using System.Linq;
using System.Runtime.InteropServices;

namespace ClaudeViernes;

/// Is Claude running? Claude Code's claude.exe and the Claude desktop app (also claude.exe) both count.
public static class Presence
{
    public static bool ClaudeRunning()
    {
        var found = Process.GetProcessesByName("claude");
        bool any = found.Length > 0;
        foreach (var p in found) p.Dispose();
        return any;
    }
}

/// Finds and brings forward the app running Claude: the Claude app, VS Code, Windows Terminal or a console.
public static class Host
{
    public static void Activate(string? sessionId)
    {
        var h = Find(sessionId);
        if (h != IntPtr.Zero) Focus(h);
    }

    /// The main window of the app hosting a session: the first of its Claude Code's ancestors with a
    /// window (Windows Terminal, VS Code...), else from what the hook noted, else the likeliest one.
    public static IntPtr Find(string? sessionId)
    {
        var meta = sessionId == null ? Array.Empty<string>() : StatusModel.Meta(sessionId);
        if (meta.Length > 3)
            foreach (var s in meta[3].Split(' ', StringSplitOptions.RemoveEmptyEntries))
            {
                if (!int.TryParse(s, out var pid)) continue;
                try
                {
                    using var p = Process.GetProcessById(pid);
                    if (p.HasExited) continue;
                    var h = p.MainWindowHandle;
                    if (h != IntPtr.Zero && IsWindowVisible(h)) return h;
                }
                catch { }
            }
        string entry = meta.Length > 7 ? meta[7] : "", host = meta.Length > 8 ? meta[8] : "";
        string[] names = entry == "claude-desktop" ? new[] { "claude" }
            : host == "vscode" ? new[] { "Code", "Cursor", "Windsurf" }
            : host == "wt" ? new[] { "WindowsTerminal" }
            : new[] { "WindowsTerminal", "Code", "pwsh", "powershell", "cmd", "claude" };
        foreach (var name in names)
        {
            foreach (var p in Process.GetProcessesByName(name))
            {
                using (p)
                {
                    var h = p.MainWindowHandle;   // claude.exe has one only for the desktop app
                    if (h != IntPtr.Zero) return h;
                }
            }
        }
        return IntPtr.Zero;
    }

    /// The name of the process owning the window hosting a session ("Code", "WindowsTerminal"...), or null.
    public static string? ProcessOf(string? sessionId)
    {
        var h = Find(sessionId);
        return h == IntPtr.Zero ? null : Keyboard.ProcessName(h);
    }

    /// Whether you're looking at the window hosting this session (it's in front).
    public static bool LookingAt(string sessionId)
    {
        var h = Find(sessionId);
        return h != IntPtr.Zero && GetAncestor(GetForegroundWindow(), 3 /* GA_ROOTOWNER */) == GetAncestor(h, 3);
    }

    public static void Focus(IntPtr h)
    {
        if (IsIconic(h)) ShowWindow(h, 9 /* SW_RESTORE */);
        SetForegroundWindow(h);
    }

    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr hWnd, uint flags);
}
