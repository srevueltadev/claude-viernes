using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;

namespace ClaudeViernes;

public enum Mood { Idle, Working, Waiting, Done }

public sealed record Session(string Id, string State, double Since, double WorkStart, double Updated, string Tool, string Detail = "");

/// What to show: the sprite scene, its time, and the words. Alert: Short in amber (the 5-hour limit nearly used).
public sealed record SceneInfo(Mood Mood, string Key, double T, string Title, string Subtitle, string Short, bool Alert = false);

/// A session on the Sessions page.
public sealed record SessionChip(string Id, string Name, Mood State, double WorkStart);

/// Reads the session files the hook writes and works out the mood. A port of the Mac app's StatusModel.
public sealed class StatusModel
{
    public const double DoneHold = 60, StaleWorking = 20 * 60;
    static readonly Stopwatch Clock = Stopwatch.StartNew();
    public static double Now() => Clock.Elapsed.TotalSeconds;

    public Mood Mood { get; private set; } = Mood.Idle;
    public double AnimStart { get; private set; } = Now();
    public IReadOnlyList<Session> Sessions => sessions;
    public bool Previewing => preview != null;
    public event Action<Mood>? MoodChanged;

    List<Session> sessions = new();
    (Mood mood, double until, string activity, string celebration)? preview;
    readonly TranscriptReader reader = new();
    public static double Epoch() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;
    /// While the assistant listens: what it heard so far (set by the listener).
    public string? Listening;

    public void Tick()
    {
        sessions = ReadSessions();
        var m = Compute();
        if (preview is { } p)
        {
            if (Now() < p.until) m = p.mood; else preview = null;
        }
        if (m != Mood)
        {
            Mood = m;
            AnimStart = Now();
            MoodChanged?.Invoke(m);
        }
    }

    /// Shows a mood for a while, as if Claude were in it (menu → Preview, and the screenshot tests).
    public void StartPreview(Mood m, string activity = "command", string celebration = "normal", double seconds = 12)
    {
        preview = (m, Now() + seconds, activity, celebration);
        Mood = m == Mood.Idle ? Mood.Working : Mood.Idle;   // force a change so the animation restarts
        Tick();
    }

    static List<Session> ReadSessions()
    {
        var list = new List<Session>();
        if (!Directory.Exists(Paths.Sessions)) return list;
        double now = Epoch();
        foreach (var path in Directory.GetFiles(Paths.Sessions))
        {
            var name = Path.GetFileName(path);
            if (name.StartsWith(".") || name.EndsWith(".tmp")) continue;
            string text;
            try { text = File.ReadAllText(path); } catch { continue; }
            var parts = text.Trim().Split(' ', 6);
            if (parts.Length < 4 || !double.TryParse(parts[1], out var since) || !double.TryParse(parts[2], out var ws)
                || !double.TryParse(parts[3], out var up)) continue;
            if (now - up > 12 * 3600) { try { File.Delete(path); } catch { } continue; }   // abandoned session
            list.Add(new Session(name, parts[0], since, ws, up, parts.Length > 4 ? parts[4] : "", parts.Length > 5 ? parts[5] : ""));
        }
        return list;
    }

    public IEnumerable<Session> Working => sessions.Where(s => s.State == "working" && Epoch() - s.Updated < StaleWorking);
    public IEnumerable<Session> Waiting => sessions.Where(s => s.State == "waiting");
    public IEnumerable<Session> Done => sessions.Where(s => s.State == "done" && Epoch() - s.Since < DoneHold);

    Mood Compute() =>
        Waiting.Any() ? Mood.Waiting : Working.Any() ? Mood.Working : Done.Any() ? Mood.Done : Mood.Idle;

    /// The session the bar is about: the one driving the mood, else the most recent.
    public Session? FocusSession
    {
        get
        {
            var group = (Mood switch { Mood.Waiting => Waiting, Mood.Working => Working, Mood.Done => Done, _ => sessions }).ToList();
            if (group.Count == 0) group = sessions;
            return group.OrderByDescending(s => s.Updated).FirstOrDefault();
        }
    }

    public static string[] Meta(string sid)
    {
        try { return File.ReadAllText(Path.Combine(Paths.Meta, sid)).Split('\n'); } catch { return Array.Empty<string>(); }
    }

    public SceneInfo Scene()
    {
        var sc = MakeScene();
        if (Listening is string heard)
            sc = sc with { Title = Listener.Name, Subtitle = heard == "" ? (Voice.Es ? "Escuchando…" : "Listening…") : $"“{heard}”" };
        return sc;
    }

    SceneInfo MakeScene()
    {
        double t = Now() - AnimStart;
        double now = Epoch();
        bool isPreview = preview != null;
        bool heavy = !isPreview && FocusContextPct() is double pct && pct >= 80;
        switch (Mood)
        {
            case Mood.Waiting:
            {
                int n = Waiting.Count();
                var sub = n > 1 ? $"{n} sessions are asking for permission" : "Claude is asking for permission";
                // What it asks for, so you know what ✓ Yes would allow.
                var s = Waiting.OrderByDescending(x => x.Updated).FirstOrDefault();
                string? what = isPreview ? "$ npm test" : s != null && s.Tool != "" ? PermissionLabel(s.Tool, s.Detail) : null;
                if (what != null) sub = n > 1 ? $"{n} asking · Allow? {what}" : $"Allow? {what}";
                return new SceneInfo(Mood, "waiting", t, "Needs you", sub, "!");
            }
            case Mood.Working:
            {
                var dots = new string('.', (int)(t * 2.5) % 4);
                var w = Working.OrderByDescending(s => s.Updated).ToList();
                string activity, sub;
                double secs;
                if (preview is { } p)
                {
                    activity = p.activity;
                    secs = activity == "coffee" ? 700 + t : t;
                    sub = $"{Label(SampleTool(activity))} · {Duration(t)}";
                }
                else if (w.Count > 0)
                {
                    activity = Activity(w[0].Tool);
                    secs = now - w[0].WorkStart;
                    // With a file or command the label can run long: the time first, so it's never cut off.
                    sub = w[0].Detail == "" ? $"{Label(w[0].Tool)} · {Duration(secs)}" : $"{Duration(secs)} · {Label(w[0].Tool, w[0].Detail)}";
                    if (w.Count > 1) sub += $" · {w.Count} sessions";
                    // Every other 6 s: Claude's own latest words this turn ("I'll check the tests first…").
                    if ((int)(t / 6) % 2 == 1 && Details(w[0].Id) is { LastTextAt: DateTime at } d && d.LastText != ""
                        && new DateTimeOffset(at, TimeSpan.Zero).ToUnixTimeSeconds() >= w[0].WorkStart - 1)
                        sub = $"{Duration(secs)} · “{OneLine(d.LastText)}”";
                }
                else { activity = "build"; secs = t; sub = "Working"; }
                if (heavy) sub = "Context nearly full · " + sub;
                int seed = (int)((long)(w.FirstOrDefault()?.WorkStart ?? 0) % SpinnerVerbs.Length);
                var verb = SpinnerVerbs[(seed + (int)(t / 3.2) * 11) % SpinnerVerbs.Length];
                // A fright when a tool failed; a coffee break of 4.5 s every 22 s on long jobs (10+ min).
                var key = "work-" + (activity == "coffee" ? "command" : activity);
                double st = t;
                if (isPreview && preview!.Value.activity == "oops") { key = "oops"; st = t % 4; }
                else if (isPreview && preview!.Value.activity == "coffee") { key = "coffee"; st = t % 4.5; }
                else if (!isPreview && w.Count > 0 && Fright(w[0].Id) is double f) { key = "oops"; st = f; }
                else if (secs > 600 && t % 22 > 17.5) { key = "coffee"; st = t % 22 - 17.5; }
                return new SceneInfo(Mood, key, st, verb + dots, sub, Short(secs));
            }
            case Mood.Done:
            {
                var sub = "All finished";
                var cel = preview?.celebration ?? "normal";
                var s = Done.OrderByDescending(x => x.Since).FirstOrDefault();
                if (preview == null && s != null && s.WorkStart > 0 && s.Since > s.WorkStart)
                {
                    sub = TurnSummary(s);
                    cel = Celebration(s.Id, s.WorkStart);
                }
                else if (isPreview) sub += " · " + ChangesText((3, 120, 45));
                sub = cel switch { "push" => "Pushed · ", "commit" => "Committed · ", "tests" => "Tests passed · ", _ => "" } + sub;
                return new SceneInfo(Mood, "done-" + cel, t, "Done!", sub, "✓");
            }
            default:
            {
                bool night = IsNight();
                var sub = night ? "Waiting for your prompt · zzz" : "Waiting for your prompt";
                string shortText = "";
                if (!isPreview && UsageAlert() is var (text, pct5)) { sub += " · " + text; shortText = $"{pct5}%"; }
                return new SceneInfo(Mood, night ? "sleep" : "idle", t, night ? "Sleeping" : "Ready", sub, shortText, shortText != "");
            }
        }
    }

    // MARK: Details from the transcripts

    public SessionDetails? Details(string? sid)
    {
        if (sid == null) return null;
        var meta = Meta(sid);
        return meta.Length > 0 ? reader.Details(meta[0]) : null;
    }

    /// Context used by a session, in percent of its window.
    public double? ContextPct(string? sid)
    {
        if (Context.Of(sid, Details(sid)) is not Context.Info c || c.Limit <= 0) return null;
        return 100.0 * c.Tokens / c.Limit;
    }

    double? ctxCache; double ctxAt = -1e9; string? ctxSid;
    public double? FocusContextPct()
    {
        var sid = FocusSession?.Id;
        if (Now() - ctxAt < 1 && sid == ctxSid) return ctxCache;
        ctxAt = Now(); ctxSid = sid;
        return ctxCache = ContextPct(sid);
    }

    /// "Finished in 3m · 2 files +6 −5" for a session that's done.
    public string TurnSummary(Session s)
    {
        var sub = s.WorkStart > 0 && s.Since > s.WorkStart ? $"Finished in {Duration(s.Since - s.WorkStart)}" : "All finished";
        if (s.WorkStart > 0 && Details(s.Id)?.Changes(FromEpoch(s.WorkStart - 1)) is { } ch) sub += " · " + ChangesText(ch);
        return sub;
    }

    public int? FilesChanged(Session s) =>
        s.WorkStart > 0 ? Details(s.Id)?.Changes(FromEpoch(s.WorkStart - 1))?.Files : null;

    public static DateTime FromEpoch(double secs) => DateTimeOffset.FromUnixTimeMilliseconds((long)(secs * 1000)).UtcDateTime;

    public static string ChangesText((int Files, int Added, int Removed) c) =>
        $"{c.Files} file{(c.Files == 1 ? "" : "s")} +{c.Added} −{c.Removed}";

    /// The files the finished turn changed (for its diff), or null.
    public List<string>? TurnFiles()
    {
        if (Previewing || Mood != Mood.Done || Done.OrderByDescending(x => x.Since).FirstOrDefault() is not Session s || s.WorkStart <= 0) return null;
        var since = FromEpoch(s.WorkStart - 1);
        var edits = Details(s.Id)?.Edits.Where(e => e.At >= since).Select(e => e.Path).ToList();
        return edits is { Count: > 0 } ? edits : null;
    }

    /// The file the status page names, to open: the one being edited or read now.
    public string? FileToOpen()
    {
        if (Previewing || Mood != Mood.Working) return null;
        var s = Working.OrderByDescending(x => x.Updated).FirstOrDefault();
        if (s == null || !(s.Tool is "Edit" or "MultiEdit" or "Write" or "NotebookEdit" or "Read") || s.Detail.Length < 3) return null;
        return Path.IsPathRooted(s.Detail) ? s.Detail : null;
    }

    readonly Dictionary<string, (double stamp, double start)> frights = new();
    readonly Dictionary<string, double> frightCheck = new();
    /// Seconds since a tool failed in this session (the hook logs it), while the fright lasts (3 s).
    public double? Fright(string sid)
    {
        double now = Now();
        if (now - frightCheck.GetValueOrDefault(sid) >= 0.5)
        {
            frightCheck[sid] = now;
            try
            {
                var file = Path.Combine(Paths.Events, sid);
                if (File.Exists(file))
                {
                    var last = File.ReadAllLines(file).Reverse().FirstOrDefault(l => l.StartsWith("fail "));
                    if (last != null && double.TryParse(last[5..], out var ts) && (!frights.TryGetValue(sid, out var f) || f.stamp != ts) && Epoch() - ts < 5)
                        frights[sid] = (ts, now);
                }
            }
            catch { }
        }
        return frights.TryGetValue(sid, out var fr) && now - fr.start < 3 ? now - fr.start : null;
    }

    /// ("5h 92% ↻38m", 92) once the 5-hour limit is 90% used.
    (DateTime at, Usage.Plan? plan) usageCache;
    public Usage.Plan? AccountUsage()
    {
        if (DateTime.UtcNow - usageCache.at > TimeSpan.FromSeconds(2)) usageCache = (DateTime.UtcNow, Usage.Latest());
        return usageCache.plan;
    }

    public (string text, int pct)? UsageAlert()
    {
        if (AccountUsage() is not { FiveHour: double pct } u || pct < 90) return null;
        var reset = u.FiveReset is double r ? " ↻" + Usage.ResetIn(r) : "";
        return ($"5h {Math.Round(pct)}%{reset}", (int)Math.Round(pct));
    }

    // MARK: Sessions

    /// The session's project (its repository or folder).
    public static string Project(string sid)
    {
        var m = Meta(sid);
        if (m.Length > 4 && m[4] != "") return m[4];
        return m.Length > 1 ? Path.GetFileName(m[1].TrimEnd('\\', '/')) : "";
    }

    /// The session's permission mode as the hook last saw it (line 10 on Windows).
    public static string PermissionModeOf(string[] meta) => meta.Length > 9 ? meta[9].Trim() : "";

    /// Every open session: those that need you first, then at work, then done, then the newest.
    public List<SessionChip> SessionChips()
    {
        double now = Epoch();
        return sessions.Select(s =>
        {
            var state = s.State switch
            {
                "waiting" => Mood.Waiting,
                "working" when now - s.Updated < StaleWorking => Mood.Working,
                "done" when now - s.Since < DoneHold => Mood.Done,
                _ => Mood.Idle,
            };
            var m = Meta(s.Id);
            var name = Project(s.Id);
            if (m.Length > 5 && m[5] != "") name += $" ({m[5]})";
            if (name == "") name = "Session";
            return (chip: new SessionChip(s.Id, name, state, s.WorkStart), s.Updated);
        })
        .OrderBy(x => x.chip.State switch { Mood.Waiting => 0, Mood.Working => 1, Mood.Done => 2, _ => 3 })
        .ThenByDescending(x => x.Updated).Select(x => x.chip).ToList();
    }

    /// Closes a session: its Claude Code quits, and its files here go. The conversation stays in its
    /// transcript (/resume). false when its Claude Code process can't be found.
    public bool Close(string sid)
    {
        var m = Meta(sid);
        var pids = (m.Length > 3 ? m[3] : "").Split(' ', StringSplitOptions.RemoveEmptyEntries).Select(x => int.TryParse(x, out var p) ? p : 0);
        var claude = pids.FirstOrDefault(Ancestors.IsClaude);
        if (claude != 0) try { using var p = Process.GetProcessById(claude); p.Kill(); } catch { claude = 0; }
        foreach (var dir in new[] { Paths.Sessions, Paths.Meta, Paths.Events })
            try { File.Delete(Path.Combine(dir, sid)); } catch { }
        sessions.RemoveAll(s => s.Id == sid);
        return claude != 0;
    }

    // MARK: Words

    /// A message as one short line: no markdown marks, no line breaks.
    public static string OneLine(string text, int max = 160)
    {
        var flat = System.Text.RegularExpressions.Regex.Replace(text, "[#*`>_]+", "");
        flat = string.Join(" ", flat.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
        return flat.Length > max ? flat[..max] + "…" : flat;
    }

    /// What a permission request would allow: "$ rm -rf build", "Edit main.swift", "Open github.com".
    public static string PermissionLabel(string tool, string detail)
    {
        var file = Path.GetFileName(detail);
        switch (tool)
        {
            case "Bash": case "PowerShell": return detail == "" ? "Run a command" : detail;
            case "Edit": case "MultiEdit": case "NotebookEdit": return detail == "" ? "Edit a file" : $"Edit {file}";
            case "Write": return detail == "" ? "Write a file" : $"Write {file}";
            case "Read": return detail == "" ? "Read a file" : $"Read {file}";
            case "WebFetch": return "Open " + (Uri.TryCreate(detail, UriKind.Absolute, out var u) ? u.Host : "a web page");
            case "WebSearch": return detail == "" ? "Search the web" : $"Search the web: {detail}";
            case "Grep": case "Glob": return detail == "" ? "Search files" : $"Search for {detail}";
        }
        if (tool.StartsWith("mcp__"))
        {
            var parts = tool[5..].Split("__");
            return parts.Length >= 2 ? $"{parts[0]}: {string.Join(" ", parts.Skip(1))}" : tool;
        }
        return $"Use {tool}";
    }

    /// With what the tool works on: "Editing main.swift", "Run the tests".
    public static string Label(string tool, string detail)
    {
        if (detail == "") return Label(tool);
        var file = Path.GetFileName(detail);
        return tool switch
        {
            "Edit" or "MultiEdit" or "NotebookEdit" => $"Editing {file}",
            "Write" => $"Writing {file}",
            "Read" => $"Reading {file}",
            "Bash" or "PowerShell" => detail,
            "WebFetch" => Uri.TryCreate(detail, UriKind.Absolute, out var u) ? $"Reading {u.Host}" : Label(tool),
            "WebSearch" => $"Searching the web: {detail}",
            "Grep" or "Glob" => $"Searching for {detail}",
            _ => Label(tool),
        };
    }

    static string Short(double secs)
    {
        int s = (int)Math.Max(0, secs);
        return s < 60 ? $"{s}s" : s < 3600 ? $"{s / 60}m" : $"{s / 3600}h";
    }

    /// 11 pm to 6 am, like the Mac.
    static bool IsNight()
    {
        if (!Settings.Get("NightMode", true)) return false;
        int h = DateTime.Now.Hour;
        return h >= 23 || h < 6;
    }

    /// What a finished turn achieved, from the events the hook logged.
    static string Celebration(string sid, double since)
    {
        var rank = new Dictionary<string, int> { ["normal"] = 0, ["tests"] = 1, ["commit"] = 2, ["push"] = 3 };
        string best = "normal";
        try
        {
            foreach (var line in File.ReadAllLines(Path.Combine(Paths.Events, sid)))
            {
                var parts = line.Split(' ');
                if (parts.Length < 2 || !double.TryParse(parts[1], out var ts) || ts < since - 1) continue;
                if (rank.TryGetValue(parts[0], out var r) && r > rank[best]) best = parts[0];
            }
        }
        catch { }
        return best;
    }

    public static string Activity(string tool)
    {
        switch (tool)
        {
            case "Bash": case "BashOutput": case "KillShell": case "Monitor": case "PowerShell": return "command";
            case "Edit": case "MultiEdit": case "Write": case "NotebookEdit": case "TodoWrite": return "write";
            case "Read": return "read";
            case "Grep": case "Glob": case "LS": case "ToolSearch": return "search";
            case "WebFetch": case "WebSearch": return "web";
            case "Task": case "Agent": return "agent";
            case "": return "think";
        }
        var t = tool.ToLowerInvariant();
        if (t.Contains("browser") || t.Contains("chrome") || t.Contains("fetch")) return "web";
        if (t.Contains("search") || t.Contains("find")) return "search";
        return "build";
    }

    static string SampleTool(string activity) => activity switch
    {
        "read" => "Read", "write" => "Edit", "command" => "Bash", "web" => "WebFetch",
        "search" => "Grep", "agent" => "Agent", "think" => "", "oops" or "coffee" => "Bash", _ => "mcp__x",
    };

    public static string Label(string tool) => tool switch
    {
        "" => "Thinking",
        "Bash" or "BashOutput" or "KillShell" or "PowerShell" => "Running a command",
        "Edit" or "MultiEdit" or "Write" or "NotebookEdit" => "Editing files",
        "Read" => "Reading files",
        "Grep" or "Glob" or "LS" => "Searching the code",
        "WebFetch" or "WebSearch" => "Browsing the web",
        "Task" or "Agent" => "Running a subagent",
        "TodoWrite" => "Planning",
        _ => tool.StartsWith("mcp__") ? "Using a tool" : tool,
    };

    public static string Duration(double secs)
    {
        int s = (int)Math.Max(0, secs);
        if (s < 60) return $"{s}s";
        if (s < 3600) return $"{s / 60}m {s % 60}s";
        return $"{s / 3600}h {s % 3600 / 60}m";
    }

    /// The playful words Claude Code shows while it works (same list as the Mac).
    static readonly string[] SpinnerVerbs =
    {
        "Forging", "Herding", "Stewing", "Brewing", "Ideating", "Crafting", "Honking",
        "Hustling", "Whirring", "Thinking", "Clauding", "Doodling", "Noodling", "Hatching",
        "Finagling", "Churning", "Shucking", "Puttering", "Tinkering", "Moseying", "Conjuring",
        "Mustering", "Wrangling", "Pondering", "Crunching", "Cogitating", "Marinating", "Simmering",
    };
}
