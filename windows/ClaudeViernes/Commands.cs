using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace ClaudeViernes;

public enum CommandKind { Builtin, Project, User, Plugin, Reply, Model, Copy, Mode }

/// A button on the "/" page. Recent: one you used lately (shown first). Current: the session's model.
public sealed record SlashCommand(string Name, CommandKind Kind, bool Recent = false, bool Current = false);

/// Every command you can type after "/": a port of the Mac app's CommandCatalog.
public static class CommandCatalog
{
    /// Claude Code's own commands, most useful first. true: only where there's a terminal
    /// (they open terminal dialogs the Claude app and the VS Code panel don't have).
    static readonly (string name, bool terminalOnly)[] Builtins =
    {
        ("compact", false), ("clear", false), ("context", false), ("usage", false), ("model", false),
        ("rewind", false), ("resume", true), ("code-review", false),
        // (the project's and your own commands go here)
        ("simplify", false), ("security-review", false), ("init", false), ("memory", false),
        ("export", false), ("status", false), ("loop", false), ("schedule", false),
        ("fewer-permission-prompts", false), ("agents", false), ("mcp", false), ("plugin", false),
        ("help", false), ("cost", false), ("review", false), ("pr-comments", false), ("add-dir", false),
        ("todos", false), ("fast", false), ("output-style", false), ("release-notes", false), ("feedback", false),
        ("ide", true), ("vim", true), ("theme", true), ("login", true), ("logout", true),
        ("upgrade", true), ("privacy-settings", true), ("install-github-app", true), ("sandbox", true),
        ("doctor", true), ("config", true), ("permissions", true), ("hooks", true),
        ("statusline", true), ("terminal-setup", true), ("exit", true),
    };
    const int CoreCount = 8;

    public static List<SlashCommand> Load(bool noTerminal, IEnumerable<string> projectCommands)
    {
        var list = new List<SlashCommand>();
        var seen = new HashSet<string>();
        void Add(string name, CommandKind kind)
        {
            var n = new string(name.Where(c => char.IsLetterOrDigit(c) || "-_:.".Contains(c)).ToArray());
            if (n.Length > 0 && seen.Add(n)) list.Add(new SlashCommand(n, kind));
        }
        var builtins = Builtins.Where(b => !(noTerminal && b.terminalOnly)).Select(b => b.name).ToList();
        foreach (var b in builtins.Take(CoreCount)) Add(b, CommandKind.Builtin);
        foreach (var p in projectCommands) Add(p, CommandKind.Project);
        var claude = Paths.Claude;
        foreach (var c in MarkdownNames(Path.Combine(claude, "commands"))) Add(c, CommandKind.User);
        foreach (var s in SkillNames(Path.Combine(claude, "skills"))) Add(s, CommandKind.User);
        foreach (var b in builtins.Skip(CoreCount)) Add(b, CommandKind.Builtin);
        foreach (var (plugin, dir) in EnabledPlugins(claude).Concat(SyncedPlugins(claude)))
        {
            foreach (var c in MarkdownNames(Path.Combine(dir, "commands"))) Add($"{plugin}:{c}", CommandKind.Plugin);
            foreach (var s in SkillNames(Path.Combine(dir, "skills"), nested: true)) Add($"{plugin}:{s}", CommandKind.Plugin);
        }
        // Skills synced from claude.ai, invoked as anthropic-skills:<name>.
        if (SyncedFolder(Path.Combine(claude, "skills", "synced")) is string mine)
            foreach (var s in SkillNames(mine)) Add($"anthropic-skills:{s}", CommandKind.Plugin);
        // The ones you used lately come first, newest first (only those this session can run).
        var recent = new List<SlashCommand>();
        foreach (var name in RecentNames())
        {
            if (recent.Count >= 5) break;
            int i = list.FindIndex(c => c.Name == name);
            if (i < 0) continue;
            recent.Add(list[i] with { Recent = true });
            list.RemoveAt(i);
        }
        return recent.Concat(list).ToList();
    }

    /// Slash commands from Claude Code's prompt history (~/.claude/history.jsonl), newest first, each once.
    /// Only the end of the file is read: it holds every prompt ever typed and only grows.
    static List<string> RecentNames()
    {
        var names = new List<string>();
        try
        {
            var path = Path.Combine(Paths.Claude, "history.jsonl");
            if (!File.Exists(path)) return names;
            using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            fs.Seek(Math.Max(0, fs.Length - 256_000), SeekOrigin.Begin);
            var lines = new StreamReader(fs, Encoding.UTF8).ReadToEnd().Split('\n');
            var seen = new HashSet<string>();
            for (int i = lines.Length - 1; i >= 0 && names.Count < 40; i--)
            {
                try
                {
                    using var doc = JsonDocument.Parse(lines[i]);
                    if (!doc.RootElement.TryGetProperty("display", out var d) || d.GetString() is not { Length: > 1 } text || !text.StartsWith('/')) continue;
                    var name = new string(text[1..].TakeWhile(c => !char.IsWhiteSpace(c)).ToArray());
                    if (seen.Add(name)) names.Add(name);
                }
                catch { }
            }
        }
        catch { }
        return names;
    }

    static IEnumerable<string> MarkdownNames(string dir)
    {
        try { return Directory.GetFiles(dir, "*.md").Select(Path.GetFileNameWithoutExtension).OrderBy(n => n).ToList()!; }
        catch { return Array.Empty<string>(); }
    }

    /// Skill folders with a SKILL.md, by their `name:`. Skips `user-invocable: false` and "synced".
    static IEnumerable<string> SkillNames(string dir, bool nested = false)
    {
        string[] folders;
        try { folders = Directory.GetDirectories(dir); } catch { return Array.Empty<string>(); }
        var names = new List<string>();
        foreach (var sub in folders)
        {
            var f = Path.GetFileName(sub);
            if (f == "synced" || f.StartsWith(".")) continue;
            var skill = Path.Combine(sub, "SKILL.md");
            if (!File.Exists(skill)) { if (nested) names.AddRange(SkillNames(sub)); continue; }
            var meta = Frontmatter(skill);
            if (meta.TryGetValue("user-invocable", out var inv) && inv.Equals("false", StringComparison.OrdinalIgnoreCase)) continue;
            names.Add(meta.TryGetValue("name", out var n) && n.Length > 0 ? n : f);
        }
        names.Sort();
        return names;
    }

    static Dictionary<string, string> Frontmatter(string path)
    {
        var d = new Dictionary<string, string>();
        try
        {
            using var r = new StreamReader(path);
            var buf = new char[4096];
            var text = new string(buf, 0, r.Read(buf, 0, buf.Length));
            if (!text.StartsWith("---")) return d;
            foreach (var line in text.Split('\n').Skip(1))
            {
                if (line.StartsWith("---")) break;
                if (line.StartsWith(" ")) continue;
                int i = line.IndexOf(':');
                if (i <= 0) continue;
                d[line[..i].Trim()] = line[(i + 1)..].Trim().Trim('"', '\'', '\r');
            }
        }
        catch { }
        return d;
    }

    static IEnumerable<(string, string)> EnabledPlugins(string claude)
    {
        var result = new List<(string, string)>();
        try
        {
            using var settings = JsonDocument.Parse(File.ReadAllText(Path.Combine(claude, "settings.json")));
            using var installed = JsonDocument.Parse(File.ReadAllText(Path.Combine(claude, "plugins", "installed_plugins.json")));
            if (!settings.RootElement.TryGetProperty("enabledPlugins", out var enabled) || enabled.ValueKind != JsonValueKind.Object) return result;
            if (!installed.RootElement.TryGetProperty("plugins", out var plugins)) return result;
            foreach (var p in enabled.EnumerateObject().OrderBy(p => p.Name))
            {
                if (p.Value.ValueKind != JsonValueKind.True || !plugins.TryGetProperty(p.Name, out var entries)
                    || entries.ValueKind != JsonValueKind.Array || entries.GetArrayLength() == 0) continue;
                if (entries[0].TryGetProperty("installPath", out var path) && path.GetString() is string dir)
                    result.Add((p.Name.Split('@')[0], dir));
            }
        }
        catch { }
        return result;
    }

    /// claude.ai syncs plugins and skills per account into "<org>_<account>" folders; only the logged-in one counts.
    static string? SyncedFolder(string root)
    {
        var account = Usage.CurrentAccount();
        if (account == "") return null;
        try { return Directory.GetDirectories(root).FirstOrDefault(d => Path.GetFileName(d).EndsWith("_" + account)); }
        catch { return null; }
    }

    static IEnumerable<(string, string)> SyncedPlugins(string claude)
    {
        if (SyncedFolder(Path.Combine(claude, "plugins", "synced")) is not string dir) return Array.Empty<(string, string)>();
        try
        {
            return Directory.GetDirectories(dir).Where(d => !Path.GetFileName(d).StartsWith("."))
                .OrderBy(d => d).Select(d => (Path.GetFileName(d), d)).ToList();
        }
        catch { return Array.Empty<(string, string)>(); }
    }
}

/// Typing into the app running Claude, with Windows' own keyboard input (no permission needed).
public static class Keyboard
{
    public const ushort Enter = 0x0D, Escape = 0x1B;

    /// The window to type into: the one you're in if it's a terminal, editor or the Claude app,
    /// else the window of the session the bar is about. Brings it forward and waits until it's in front,
    /// so keys never land somewhere else. Calls back on the UI thread with whether it's ready.
    /// preferFront: false to always go to that session's own window (answers, Stop, /compact).
    public static void WithTarget(string? sessionId, Action<IntPtr, string> ready, Action failed, bool preferFront = true)
    {
        var front = GetForegroundWindow();
        if (preferFront && IsClaudeHost(front)) { ready(front, ProcessName(front)); return; }
        var target = Host.Find(sessionId);
        if (target == IntPtr.Zero) { failed(); return; }
        if (GetForegroundWindow() == target) { ready(target, ProcessName(target)); return; }
        Host.Focus(target);
        var ui = SynchronizationContext.Current;
        Task.Run(async () =>
        {
            for (int i = 0; i < 25; i++)
            {
                if (GetForegroundWindow() == target) { await Task.Delay(120); ui?.Post(_ => ready(target, ProcessName(target)), null); return; }
                await Task.Delay(40);
            }
            ui?.Post(_ => failed(), null);
        });
    }

    static readonly string[] Hosts = { "WindowsTerminal", "Code", "Cursor", "Windsurf", "pwsh", "powershell", "cmd", "conhost", "claude", "OpenConsole" };

    static bool IsClaudeHost(IntPtr h) => h != IntPtr.Zero && Hosts.Contains(ProcessName(h), StringComparer.OrdinalIgnoreCase);

    public static string ProcessName(IntPtr h)
    {
        GetWindowThreadProcessId(h, out uint pid);
        try { using var p = Process.GetProcessById((int)pid); return p.ProcessName; } catch { return ""; }
    }

    /// Whether the window has no terminal (the Claude app, VS Code's panel): terminal-only commands are left out.
    public static bool NoTerminal(string processName, string[] meta) =>
        processName.Equals("claude", StringComparison.OrdinalIgnoreCase)
        || (meta.Length > 7 && (meta[7] == "claude-desktop" || meta[7] == "claude-vscode"));

    public static void Type(string text)
    {
        var inputs = new List<INPUT>();
        foreach (char ch in text)
        {
            inputs.Add(Key(0, ch, KEYEVENTF_UNICODE));
            inputs.Add(Key(0, ch, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP));
        }
        Send(inputs);
    }

    public static void Press(ushort vk) => Send(new List<INPUT> { Key(vk, 0, 0), Key(vk, 0, KEYEVENTF_KEYUP) });

    /// Shift+Tab: Claude Code's next permission mode.
    public static void ShiftTab() => Send(new List<INPUT>
    {
        Key(0x10, 0, 0), Key(0x09, 0, 0), Key(0x09, 0, KEYEVENTF_KEYUP), Key(0x10, 0, KEYEVENTF_KEYUP),
    });

    static INPUT Key(ushort vk, ushort scan, uint flags) =>
        new() { type = INPUT_KEYBOARD, u = new InputUnion { ki = new KEYBDINPUT { wVk = vk, wScan = scan, dwFlags = flags } } };

    static void Send(List<INPUT> inputs) => SendInput((uint)inputs.Count, inputs.ToArray(), Marshal.SizeOf<INPUT>());

    const uint INPUT_KEYBOARD = 1, KEYEVENTF_KEYUP = 0x0002, KEYEVENTF_UNICODE = 0x0004;

    [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public InputUnion u; }
    [StructLayout(LayoutKind.Explicit)] struct InputUnion
    {
        [FieldOffset(0)] public MOUSEINPUT mi;
        [FieldOffset(0)] public KEYBDINPUT ki;
    }
    [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT { public ushort wVk; public ushort wScan; public uint dwFlags, time; public IntPtr dwExtraInfo; }

    [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
}
