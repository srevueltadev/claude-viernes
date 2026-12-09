using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Threading.Tasks;

namespace ClaudeViernes;

/// Plan usage (5-hour and weekly) and the logged-in account. A port of the Mac app's Stats.swift.
public static class Usage
{
    public sealed record Plan(double? FiveHour, double? FiveReset, double? Week, double? WeekReset, DateTime At);

    /// The logged-in Claude account (from ~/.claude.json), or "".
    public static string CurrentAccount()
    {
        try
        {
            using var doc = JsonDocument.Parse(File.ReadAllText(Paths.ClaudeJson));
            if (doc.RootElement.TryGetProperty("oauthAccount", out var a) && a.ValueKind == JsonValueKind.Object
                && a.TryGetProperty("accountUuid", out var u)) return u.GetString() ?? "";
        }
        catch { }
        return "";
    }

    /// The newest plan usage: from Claude Code's status line (any session: usage is account-wide)
    /// or from the Claude app's own record, whichever is newer.
    public static Plan? Latest()
    {
        var line = FromStatusLines();
        var app = FromDesktopApp();
        if (app == null) return line;
        if (line == null) return app;
        return app.At > line.At.AddMinutes(1) ? app : line;
    }

    static Plan? FromStatusLines()
    {
        if (!Directory.Exists(Paths.Status)) return null;
        var account = CurrentAccount();
        double now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        foreach (var file in new DirectoryInfo(Paths.Status).GetFiles("*.json").OrderByDescending(f => f.LastWriteTimeUtc))
        {
            try
            {
                // Snapshots tagged with another account don't count.
                var tag = Path.ChangeExtension(file.FullName, ".account");
                if (account != "" && File.Exists(tag) && File.ReadAllText(tag).Trim() is var t && t != "" && t != account) continue;
                using var doc = JsonDocument.Parse(File.ReadAllText(file.FullName));
                if (!doc.RootElement.TryGetProperty("rate_limits", out var rl) || rl.ValueKind != JsonValueKind.Object) continue;
                (double?, double?) Window(string key)
                {
                    if (!rl.TryGetProperty(key, out var w) || w.ValueKind != JsonValueKind.Object) return (null, null);
                    if (!w.TryGetProperty("used_percentage", out var u) || u.ValueKind != JsonValueKind.Number) return (null, null);
                    double? reset = w.TryGetProperty("resets_at", out var r) && r.ValueKind == JsonValueKind.Number ? r.GetDouble() : null;
                    if (reset is double rr && rr <= now) return (null, null);   // that window has reset since
                    return (u.GetDouble(), reset);
                }
                var (f, fr) = Window("five_hour");
                var (w7, wr) = Window("seven_day");
                if (f != null || w7 != null) return new Plan(f, fr, w7, wr, file.LastWriteTimeUtc);
            }
            catch { }
        }
        return null;
    }

    /// The Claude app keeps the plan usage it last saw (%APPDATA%\Claude\plan-usage-history.json).
    static Plan? FromDesktopApp()
    {
        try
        {
            var path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Claude", "plan-usage-history.json");
            if (!File.Exists(path)) return null;
            using var doc = JsonDocument.Parse(File.ReadAllText(path));
            if (!doc.RootElement.TryGetProperty("samples", out var samples) || samples.ValueKind != JsonValueKind.Array || samples.GetArrayLength() == 0) return null;
            var last = samples[samples.GetArrayLength() - 1];
            var at = DateTimeOffset.FromUnixTimeMilliseconds((long)last.GetProperty("t").GetDouble()).UtcDateTime;
            var u = last.GetProperty("u");
            // No reset times here, so a sample older than its own window is certainly out of date: drop it.
            var age = DateTime.UtcNow - at;
            double? fh = age < TimeSpan.FromHours(5) && u.TryGetProperty("fh", out var a) && a.ValueKind == JsonValueKind.Number ? a.GetDouble() : null;
            double? sd = age < TimeSpan.FromDays(7) && u.TryGetProperty("sd", out var b) && b.ValueKind == JsonValueKind.Number ? b.GetDouble() : null;
            return fh == null && sd == null ? null : new Plan(fh, null, sd, null, at);
        }
        catch { return null; }
    }

    public static string ResetIn(double epoch)
    {
        int m = (int)Math.Max(0, (epoch - DateTimeOffset.UtcNow.ToUnixTimeSeconds()) / 60);
        if (m >= 24 * 60) return $"{m / 1440}d{m % 1440 / 60}h";
        return m >= 60 ? $"{m / 60}h{m % 60}m" : $"{m}m";
    }
}

/// How full a session's context is, from the end of its transcript.
public static class Context
{
    public sealed record Info(int Tokens, int Limit, string Model);

    /// From the transcript reader's details when there are some (no extra reading), else from the file's end.
    public static Info? Of(string? sessionId, SessionDetails? d)
    {
        if (d != null && d.ContextTokens > 0) return new Info(d.ContextTokens, Limit(d.Model, d.ContextTokens), d.Model);
        return Of(sessionId);
    }

    public static Info? Of(string? sessionId)
    {
        if (sessionId == null) return null;
        var meta = StatusModel.Meta(sessionId);
        if (meta.Length == 0 || meta[0] == "" || !File.Exists(meta[0])) return null;
        try
        {
            // The last reply is near the end: read the last 256 KB and look backwards.
            using var fs = new FileStream(meta[0], FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            long start = Math.Max(0, fs.Length - 256 * 1024);
            fs.Seek(start, SeekOrigin.Begin);
            var text = new StreamReader(fs, Encoding.UTF8).ReadToEnd();
            var lines = text.Split('\n');
            for (int li = lines.Length - 1; li >= 0; li--)
            {
                var line = lines[li];
                if (!line.Contains("\"assistant\"") || !line.Contains("\"usage\"")) continue;
                try
                {
                    using var doc = JsonDocument.Parse(line);
                    var r = doc.RootElement;
                    if (r.TryGetProperty("isSidechain", out var sc) && sc.ValueKind == JsonValueKind.True) continue;
                    if (!r.TryGetProperty("message", out var msg) || !msg.TryGetProperty("usage", out var u)) continue;
                    var model = msg.TryGetProperty("model", out var m) ? m.GetString() ?? "" : "";
                    if (model == "<synthetic>") continue;
                    int N(string k) => u.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetInt32() : 0;
                    int tokens = N("input_tokens") + N("cache_read_input_tokens") + N("cache_creation_input_tokens");
                    if (tokens <= 0) continue;
                    return new Info(tokens, Limit(model, tokens), model);
                }
                catch { }
            }
        }
        catch { }
        return null;
    }

    /// The window a status line reported for this model, else a guess (1M, Haiku 200k), like the Mac.
    static int Limit(string model, int tokens)
    {
        try
        {
            if (Directory.Exists(Paths.Status))
                foreach (var file in new DirectoryInfo(Paths.Status).GetFiles("*.json").OrderByDescending(f => f.LastWriteTimeUtc))
                {
                    using var doc = JsonDocument.Parse(File.ReadAllText(file.FullName));
                    var r = doc.RootElement;
                    if (r.TryGetProperty("model", out var m) && m.TryGetProperty("id", out var id) && id.GetString() is string sid
                        && !sid.Contains("[1m]") && sid.StartsWith(model.Split('[')[0])
                        && r.TryGetProperty("context_window", out var cw) && cw.TryGetProperty("context_window_size", out var size)
                        && size.ValueKind == JsonValueKind.Number && size.GetInt32() >= tokens)
                        return size.GetInt32();
                }
        }
        catch { }
        int guess = model.ToLowerInvariant().Contains("haiku") ? 200_000 : 1_000_000;
        return tokens > guess ? 1_000_000 : guess;
    }

    public static string Compact(int n) =>
        n >= 1_000_000 ? (n % 1_000_000 == 0 ? $"{n / 1_000_000}M" : $"{n / 1_000_000.0:0.0}M")
        : n >= 1000 ? $"{Math.Round(n / 1000.0)}k" : $"{n}";
}

/// Tokens, prompts and sessions since midnight, from every Claude Code transcript. Reads only new bytes.
public sealed class TodayStats
{
    public sealed record Totals(long Tokens, int Prompts, int Sessions);
    public Totals Current { get; private set; } = new(0, 0, 0);

    readonly object gate = new();
    bool busy;
    double lastRun = -1e9;
    DateTime day = DateTime.MinValue;
    string startIso = "";
    readonly Dictionary<string, (long offset, string tail)> files = new();
    readonly Dictionary<string, long> replies = new();
    readonly HashSet<string> prompts = new(), sessions = new();

    public void Refresh(double ifOlderThan)
    {
        double now = StatusModel.Now();
        lock (gate) { if (busy || now - lastRun < ifOlderThan) return; busy = true; lastRun = now; }
        Task.Run(() =>
        {
            Totals t;
            try { t = Scan(); } catch { t = Current; }
            lock (gate) { Current = t; busy = false; }
        });
    }

    Totals Scan()
    {
        var start = DateTime.Today;
        if (start != day)
        {
            day = start;
            startIso = start.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'");   // same format as transcripts
            files.Clear(); replies.Clear(); prompts.Clear(); sessions.Clear();
        }
        var root = Path.Combine(Paths.Claude, "projects");
        if (Directory.Exists(root))
            foreach (var f in new DirectoryInfo(root).EnumerateFiles("*.jsonl", SearchOption.AllDirectories))
                if (f.LastWriteTime >= start) Read(f.FullName);
        return new Totals(replies.Values.Sum(), prompts.Count, sessions.Count);
    }

    void Read(string path)
    {
        var (offset, tail) = files.TryGetValue(path, out var v) ? v : (0L, "");
        using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
        if (fs.Length < offset) { offset = 0; tail = ""; }   // rewritten
        if (fs.Length == offset) return;
        fs.Seek(offset, SeekOrigin.Begin);
        var text = tail + new StreamReader(fs, Encoding.UTF8).ReadToEnd();
        offset = fs.Length;
        var lines = text.Split('\n');
        files[path] = (offset, lines[^1]);
        foreach (var line in lines[..^1]) if (line.Length > 0) Apply(line);
    }

    void Apply(string line)
    {
        try
        {
            using var doc = JsonDocument.Parse(line);
            var r = doc.RootElement;
            if (!r.TryGetProperty("timestamp", out var ts) || string.CompareOrdinal(ts.GetString(), startIso) < 0) return;
            if (!r.TryGetProperty("type", out var type) || !r.TryGetProperty("message", out var msg)) return;
            bool sidechain = r.TryGetProperty("isSidechain", out var sc) && sc.ValueKind == JsonValueKind.True;
            if (type.GetString() == "assistant")
            {
                if (!msg.TryGetProperty("id", out var id) || !msg.TryGetProperty("usage", out var u)) return;
                if (msg.TryGetProperty("model", out var m) && m.GetString() == "<synthetic>") return;
                long N(string k) => u.TryGetProperty(k, out var x) && x.ValueKind == JsonValueKind.Number ? x.GetInt64() : 0;
                long all = N("input_tokens") + N("cache_read_input_tokens") + N("cache_creation_input_tokens") + N("output_tokens");
                var key = id.GetString() ?? "";
                replies[key] = Math.Max(replies.TryGetValue(key, out var prev) ? prev : 0, all);   // a reply can span several lines
                if (!sidechain && r.TryGetProperty("sessionId", out var sid)) sessions.Add(sid.GetString() ?? "");
            }
            else if (type.GetString() == "user" && !sidechain && !(r.TryGetProperty("isMeta", out var meta) && meta.ValueKind == JsonValueKind.True)
                     && r.TryGetProperty("uuid", out var uuid) && IsPrompt(msg))
                prompts.Add(uuid.GetString() ?? "");
        }
        catch { }
    }

    /// Something you typed, not a tool result, command output or notice.
    static bool IsPrompt(JsonElement msg)
    {
        if (!msg.TryGetProperty("content", out var c)) return false;
        static bool Typed(string s) => !(s.StartsWith("<local-command") || s.StartsWith("Caveat:") || s.StartsWith("[Request interrupted")
                                        || s.StartsWith("<task-notification") || s.StartsWith("<system-reminder"));
        if (c.ValueKind == JsonValueKind.String) return Typed(c.GetString() ?? "");
        if (c.ValueKind != JsonValueKind.Array) return false;
        bool text = false;
        foreach (var part in c.EnumerateArray())
        {
            var t = part.TryGetProperty("type", out var pt) ? pt.GetString() : "";
            if (t == "tool_result") return false;
            if (t == "text" && part.TryGetProperty("text", out var tx) && Typed(tx.GetString() ?? "")) text = true;
        }
        return text;
    }
}
