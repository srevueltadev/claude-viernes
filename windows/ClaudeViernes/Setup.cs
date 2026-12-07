using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.Win32;

namespace ClaudeViernes;

/// Installing, connecting to Claude Code (its hooks and status line), starting at login, uninstalling.
/// Same hooks as the Mac installer (install.sh), pointing at ClaudeViernes.exe instead of shell scripts.
public static class Setup
{
    static readonly (string ev, string? matcher, string state)[] Wanted =
    {
        ("SessionStart", null, "idle"),
        ("UserPromptSubmit", null, "working"),
        ("PreToolUse", "*", "working"),
        ("PostToolUse", "*", "working"),
        ("Notification", "permission_prompt", "waiting"),
        ("PermissionRequest", "*", "waiting"),
        ("PostToolUseFailure", "*", "working"),
        ("Stop", null, "done"),
        ("SessionEnd", null, "end"),
    };

    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    const string RunName = "ClaudeViernes";

    // MARK: First run

    /// Running a downloaded copy installs it (after asking) and starts the installed one.
    /// Returns false when this process should quit.
    public static bool EnsureInstalled(Options o)
    {
        if (o.NoSetup) return true;
        var me = Environment.ProcessPath ?? "";
        if (o.Update && !SamePath(me, Paths.InstalledExe))
        {
            // A downloaded update: replace the installed copy (no questions, you said yes already) and restart.
            ReplaceInstalled(me);
            Process.Start(new ProcessStartInfo(Paths.InstalledExe, "--updated") { UseShellExecute = false });
            return false;
        }
        if (!SamePath(me, Paths.InstalledExe))
        {
            bool hadOld = Registry.CurrentUser.OpenSubKey(@"Software\" + OldName) != null;
            var answer = System.Windows.MessageBox.Show(
                "Install Claude Viernes?\n\n" +
                "• It copies itself to " + Paths.InstallDir + "\n" +
                "• It connects to Claude Code: it adds hooks to " + Paths.Settings + " (a backup is saved next to it)\n" +
                "• It starts when you log in, and shows up whenever Claude is running\n\n" +
                "It replaces Claude Buddy if you have it (keeping its settings).\n\n" +
                "You can undo all of it from its tray icon → Uninstall.",
                "Claude Viernes", System.Windows.MessageBoxButton.YesNo, System.Windows.MessageBoxImage.Question);
            if (answer != System.Windows.MessageBoxResult.Yes) return false;

            MoveFromOldName();
            ReplaceInstalled(me);
            Settings.Set("Connected", true);
            if (!hadOld) Settings.Set("StartAtLogin", true);
            Process.Start(new ProcessStartInfo(Paths.InstalledExe, "--installed") { UseShellExecute = false });
            return false;
        }
        // The installed copy: keep the hooks pointing here (and up to date), and the login item.
        if (Settings.Get("Connected", false)) ConnectHooks();
        SetStartAtLogin(Settings.Get("StartAtLogin", true));
        return true;
    }

    /// Stops any running Claude Viernes (an older one in the install folder) and copies this one in its place.
    static void ReplaceInstalled(string me)
    {
        foreach (var p in Process.GetProcessesByName("ClaudeViernes"))
        {
            using (p)
            {
                if (p.Id == Environment.ProcessId) continue;
                try { p.Kill(); p.WaitForExit(5000); } catch { }
            }
        }
        Directory.CreateDirectory(Paths.InstallDir);
        for (int i = 0; ; i++)
        {
            try { File.Copy(me, Paths.InstalledExe, overwrite: true); return; }
            catch (IOException) when (i < 20) { System.Threading.Thread.Sleep(250); }   // the old one may take a moment to let go
        }
    }

    static bool SamePath(string a, string b) =>
        string.Equals(Path.GetFullPath(a), Path.GetFullPath(b), StringComparison.OrdinalIgnoreCase);

    // MARK: Claude Code hooks

    /// How Claude Code should call us. Claude Code runs hook commands in a shell (Git Bash on Windows),
    /// so forward slashes, and quotes only when the path has a space.
    static string Exe
    {
        get
        {
            var path = (Environment.ProcessPath ?? Paths.InstalledExe).Replace('\\', '/');
            return path.Contains(' ') ? $"\"{path}\"" : path;
        }
    }

    static bool IsOurs(JsonNode? hook) =>
        hook?["command"]?.GetValue<string>() is string c && (c.Contains("ClaudeViernes") || c.Contains(OldName) || c.Contains("claudebar-hook"));

    /// Adds (or refreshes) our hooks and, if there's no status line yet, ours. Other hooks are left alone.
    /// Returns a note for the user when something couldn't be done the usual way.
    public static string? ConnectHooks()
    {
        Directory.CreateDirectory(Paths.Claude);
        JsonObject s = Load(out var before);
        var hooks = s["hooks"] as JsonObject ?? new JsonObject();
        s["hooks"] = hooks;
        foreach (var (ev, matcher, state) in Wanted)
        {
            var groups = new JsonArray();
            if (hooks[ev] is JsonArray existing)
                foreach (var g in existing.ToList())
                    if (g is JsonObject go && !(go["hooks"] is JsonArray hs && hs.Any(IsOurs)))
                        groups.Add(g.DeepClone());
            var group = new JsonObject();
            if (matcher != null) group["matcher"] = matcher;
            group["hooks"] = new JsonArray(new JsonObject
            {
                ["type"] = "command", ["command"] = $"{Exe} --hook {state}", ["timeout"] = 5,
            });
            groups.Add(group);
            hooks[ev] = groups;
        }
        string? note = null;
        if (s["statusLine"] is not JsonObject sl)
            s["statusLine"] = new JsonObject { ["type"] = "command", ["command"] = $"{Exe} --statusline" };
        else if (Ours(sl["command"]?.GetValue<string>()))
            s["statusLine"] = new JsonObject { ["type"] = "command", ["command"] = $"{Exe} --statusline" };   // the old name's, now this one
        else
            note = "You already have a Claude Code status line, so plan usage from Terminal won't show in Claude Viernes.";
        Save(s, before);
        return note;
    }

    public static void DisconnectHooks()
    {
        if (!File.Exists(Paths.Settings)) return;
        JsonObject s = Load(out var before);
        if (s["hooks"] is JsonObject hooks)
        {
            foreach (var ev in hooks.Select(kv => kv.Key).ToList())
            {
                if (hooks[ev] is not JsonArray groups) continue;
                var keep = new JsonArray();
                foreach (var g in groups.ToList())
                    if (!(g is JsonObject go && go["hooks"] is JsonArray hs && hs.Any(IsOurs))) keep.Add(g?.DeepClone());
                if (keep.Count == 0) hooks.Remove(ev); else hooks[ev] = keep;
            }
            if (hooks.Count == 0) s.Remove("hooks");
        }
        if (s["statusLine"] is JsonObject sl && Ours(sl["command"]?.GetValue<string>())) s.Remove("statusLine");
        Save(s, before);
    }

    public static bool Connected =>
        File.Exists(Paths.Settings) && File.ReadAllText(Paths.Settings).Contains("ClaudeViernes");

    static bool Ours(string? command) => command != null && (command.Contains("ClaudeViernes") || command.Contains(OldName));

    // MARK: Moving over from the old name (Claude Buddy)

    /// The app's name before it was Claude Viernes: its exe, install folder, login item and registry key.
    const string OldName = "ClaudeBuddy";

    /// Moves an install under the old name over: its settings (unless there are new ones already), then stops
    /// it and removes its login item and folder. Its hooks are replaced when this one connects.
    static void MoveFromOldName()
    {
        try
        {
            using (var old = Registry.CurrentUser.OpenSubKey(@"Software\" + OldName))
            {
                if (old != null && Registry.CurrentUser.OpenSubKey(Settings.KeyPath) == null)
                {
                    using var now = Registry.CurrentUser.CreateSubKey(Settings.KeyPath);
                    foreach (var name in old.GetValueNames())
                        if (old.GetValue(name) is object v) now.SetValue(name, v, old.GetValueKind(name));
                }
            }
            Registry.CurrentUser.DeleteSubKeyTree(@"Software\" + OldName, false);
        }
        catch { }
        try { using var run = Registry.CurrentUser.CreateSubKey(RunKey); run.DeleteValue(OldName, false); } catch { }
        foreach (var p in Process.GetProcessesByName(OldName))
            using (p) { try { p.Kill(); p.WaitForExit(5000); } catch { } }
        var oldDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), OldName);
        if (Directory.Exists(oldDir))
            for (int i = 0; i < 10; i++) { try { Directory.Delete(oldDir, true); break; } catch { System.Threading.Thread.Sleep(250); } }
    }

    static JsonObject Load(out string before)
    {
        before = File.Exists(Paths.Settings) ? File.ReadAllText(Paths.Settings) : "";
        if (before.Trim() == "") return new JsonObject();
        return JsonNode.Parse(before, documentOptions: new JsonDocumentOptions { CommentHandling = JsonCommentHandling.Skip, AllowTrailingCommas = true }) as JsonObject
            ?? throw new InvalidDataException("settings.json isn't a JSON object");
    }

    static void Save(JsonObject s, string before)
    {
        var after = s.ToJsonString(new JsonSerializerOptions { WriteIndented = true, Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
        if (after == before) return;
        var backup = Paths.Settings + ".claudebar-backup";
        if (before != "" && !File.Exists(backup)) File.WriteAllText(backup, before);   // the original, before we ever touched it
        var tmp = Paths.Settings + ".tmp";
        File.WriteAllText(tmp, after, new UTF8Encoding(false));
        File.Move(tmp, Paths.Settings, overwrite: true);
    }

    // MARK: Login item

    public static void SetStartAtLogin(bool on)
    {
        try
        {
            using var key = Registry.CurrentUser.CreateSubKey(RunKey);
            if (on) key.SetValue(RunName, $"\"{Paths.InstalledExe}\"");
            else key.DeleteValue(RunName, false);
        }
        catch { }
    }

    // MARK: Uninstall

    /// Removes the hooks, the login item, its settings and state, and (after it quits) the app itself.
    public static void Uninstall()
    {
        try { DisconnectHooks(); } catch { }
        SetStartAtLogin(false);
        try { Registry.CurrentUser.DeleteSubKeyTree(Settings.KeyPath, false); } catch { }
        try { Directory.Delete(Paths.Bar, true); } catch { }
        if (Directory.Exists(Paths.InstallDir))
        {
            Process.Start(new ProcessStartInfo("cmd.exe",
                $"/c timeout /t 2 /nobreak >nul & rmdir /s /q \"{Paths.InstallDir}\"")
            { CreateNoWindow = true, UseShellExecute = false });
        }
    }
}
