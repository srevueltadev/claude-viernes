using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;

namespace ClaudeViernes;

/// What we know about one Claude Code session, read from its transcript (.jsonl). A port of the Mac
/// app's SessionDetails: anything that isn't known for sure stays empty.
public sealed class SessionDetails
{
    public string Model = "";
    public int ContextTokens;
    public List<TaskItem> Tasks = new();
    public List<FileEdit> Edits = new();   // files Claude changed with its edit tools, oldest first
    public string LastText = "";           // Claude's latest words
    public DateTime? LastTextAt;
    public string LastCode = "";           // the latest fenced code block Claude wrote

    public sealed record FileEdit(DateTime At, string Path, int Added, int Removed);
    public sealed class TaskItem { public string Id = "", Subject = "", Active = "", Status = "pending"; }

    /// Files changed and lines added / removed since a moment (the start of a turn). null without edits.
    public (int Files, int Added, int Removed)? Changes(DateTime since)
    {
        var recent = Edits.Where(e => e.At >= since).ToList();
        if (recent.Count == 0) return null;
        return (recent.Select(e => e.Path).Distinct(StringComparer.OrdinalIgnoreCase).Count(), recent.Sum(e => e.Added), recent.Sum(e => e.Removed));
    }

    /// Tasks done out of all, and what Claude is on now. null without a list, or once all are done.
    public (int Done, int Total, string Current)? TaskProgress
    {
        get
        {
            if (!Tasks.Any(t => t.Status != "completed")) return null;
            var now = Tasks.FirstOrDefault(t => t.Status == "in_progress") ?? Tasks.FirstOrDefault(t => t.Status != "completed");
            var current = now == null ? "" : now.Status == "in_progress" && now.Active != "" ? now.Active : now.Subject;
            return (Tasks.Count(t => t.Status == "completed"), Tasks.Count, current);
        }
    }

    /// "Opus 5.5" from "claude-opus-5-5[1m]".
    public static string PrettyModel(string id)
    {
        if (!id.StartsWith("claude-")) return id;
        var baseId = System.Text.RegularExpressions.Regex.Replace(id.Replace("[1m]", ""), "[-@][0-9]{8}$", "");
        var parts = baseId[7..].Split('-');
        static bool IsNumber(string p) => p.Length > 0 && p.All(c => char.IsDigit(c) || c == '.');
        var family = parts.FirstOrDefault(p => !IsNumber(p));
        if (family == null) return id;
        var version = string.Join(".", parts.Where(p => IsNumber(p) && p.Length <= 3));
        return char.ToUpperInvariant(family[0]) + family[1..] + (version == "" ? "" : " " + version);
    }

    internal SessionDetails Copy() => new()
    {
        Model = Model, ContextTokens = ContextTokens, LastText = LastText, LastTextAt = LastTextAt, LastCode = LastCode,
        Tasks = Tasks.Select(t => new TaskItem { Id = t.Id, Subject = t.Subject, Active = t.Active, Status = t.Status }).ToList(),
        Edits = new List<FileEdit>(Edits),
    };
}

/// Reads transcripts incrementally (only the bytes appended since the last read).
public sealed class TranscriptReader
{
    sealed class Cache
    {
        public long Offset;
        public SessionDetails Details = new();
        public string Tail = "";
        public Dictionary<string, int> TaskCreates = new();   // TaskCreate tool_use id -> index, until its result names the id
        public DateTime ReadAt;
        public SessionDetails? Snapshot;
    }
    readonly Dictionary<string, Cache> cache = new();

    /// null until the session's first message, when its transcript is created. Rereads at most once a second.
    public SessionDetails? Details(string path)
    {
        if (string.IsNullOrEmpty(path)) return null;
        lock (cache)
        {
            if (cache.TryGetValue(path, out var c) && DateTime.UtcNow - c.ReadAt < TimeSpan.FromSeconds(1)) return c.Snapshot;
            if (!File.Exists(path)) return null;
            c ??= new Cache();
            try
            {
                using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                if (fs.Length < c.Offset) c = new Cache();   // rewritten
                if (fs.Length > c.Offset)
                {
                    // A long transcript read for the first time: its last 4 MB is plenty.
                    if (c.Offset == 0 && fs.Length > 4_000_000) { c.Offset = fs.Length - 4_000_000; c.Tail = null!; }
                    fs.Seek(c.Offset, SeekOrigin.Begin);
                    var text = new StreamReader(fs, Encoding.UTF8).ReadToEnd();
                    c.Offset = fs.Length;
                    var lines = ((c.Tail ?? "") + text).Split('\n');
                    int first = c.Tail == null ? 1 : 0;   // started mid-file: the first line is a fragment
                    c.Tail = lines[^1];
                    for (int i = first; i < lines.Length - 1; i++) if (lines[i].Length > 0) Apply(lines[i], c);
                }
            }
            catch { }
            c.ReadAt = DateTime.UtcNow;
            c.Snapshot = c.Details.Copy();
            cache[path] = c;
            return c.Snapshot;
        }
    }

    static string Str(JsonElement e, string name) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() ?? "" : "";

    static DateTime? Time(JsonElement r) =>
        DateTime.TryParse(Str(r, "timestamp"), null, System.Globalization.DateTimeStyles.AdjustToUniversal | System.Globalization.DateTimeStyles.AssumeUniversal, out var t) ? t : null;

    static void Apply(string line, Cache c)
    {
        try
        {
            using var doc = JsonDocument.Parse(line);
            var r = doc.RootElement;
            if (r.TryGetProperty("isSidechain", out var sc) && sc.ValueKind == JsonValueKind.True) return;   // subagents
            if (Str(r, "subtype") == "compact_boundary") c.Details.ContextTokens = 0;
            var type = Str(r, "type");
            if (type == "user") { TaskResult(r, c); EditResult(r, c); return; }
            if (type != "assistant" || !r.TryGetProperty("message", out var msg) || msg.ValueKind != JsonValueKind.Object) return;
            var model = Str(msg, "model");
            if (model == "" || model == "<synthetic>") return;
            if (msg.TryGetProperty("content", out var content) && content.ValueKind == JsonValueKind.Array)
                foreach (var part in content.EnumerateArray())
                {
                    var pt = Str(part, "type");
                    if (pt == "tool_use") TaskTool(part, c);
                    else if (pt == "text")
                    {
                        var text = Str(part, "text").Trim();
                        if (text == "") continue;
                        c.Details.LastText = text.Length > 20_000 ? text[..20_000] : text;
                        c.Details.LastTextAt = Time(r);
                        if (LastCodeBlock(text) is string code) c.Details.LastCode = code;
                    }
                }
            c.Details.Model = model;
            if (msg.TryGetProperty("usage", out var u) && u.ValueKind == JsonValueKind.Object)
            {
                int N(string k) => u.TryGetProperty(k, out var x) && x.ValueKind == JsonValueKind.Number ? x.GetInt32() : 0;
                int ctx = N("input_tokens") + N("cache_read_input_tokens") + N("cache_creation_input_tokens");
                if (ctx > 0) c.Details.ContextTokens = ctx;
            }
        }
        catch { }
    }

    /// TodoWrite sends the whole list each time; TaskCreate adds one task (its id comes back in the result)
    /// and TaskUpdate changes one by id.
    static void TaskTool(JsonElement part, Cache c)
    {
        if (!part.TryGetProperty("input", out var input) || input.ValueKind != JsonValueKind.Object) return;
        var tasks = c.Details.Tasks;
        switch (Str(part, "name"))
        {
            case "TodoWrite":
                tasks.Clear();
                if (input.TryGetProperty("todos", out var todos) && todos.ValueKind == JsonValueKind.Array)
                {
                    int i = 0;
                    foreach (var t in todos.EnumerateArray())
                        tasks.Add(new SessionDetails.TaskItem { Id = $"todo{i++}", Subject = Str(t, "content"), Active = Str(t, "activeForm"),
                                                                 Status = Str(t, "status") is { Length: > 0 } st ? st : "pending" });
                }
                c.TaskCreates.Clear();
                break;
            case "TaskCreate":
                if (Str(input, "subject") == "") return;   // a background agent, not a task
                tasks.Add(new SessionDetails.TaskItem { Id = (tasks.Count + 1).ToString(), Subject = Str(input, "subject"), Active = Str(input, "activeForm") });
                if (Str(part, "id") is { Length: > 0 } use) c.TaskCreates[use] = tasks.Count - 1;
                break;
            case "TaskUpdate":
                var task = tasks.FirstOrDefault(t => t.Id == Str(input, "taskId"));
                if (task == null) return;
                var status = Str(input, "status");
                if (status == "deleted") { tasks.Remove(task); c.TaskCreates.Clear(); return; }
                if (status != "") task.Status = status;
                if (Str(input, "subject") is { Length: > 0 } s) task.Subject = s;
                if (Str(input, "activeForm") is { Length: > 0 } a) task.Active = a;
                break;
        }
    }

    static void TaskResult(JsonElement r, Cache c)
    {
        if (c.TaskCreates.Count == 0 || !r.TryGetProperty("toolUseResult", out var res) || res.ValueKind != JsonValueKind.Object
            || !res.TryGetProperty("task", out var task) || Str(task, "id") is not { Length: > 0 } id) return;
        if (!r.TryGetProperty("message", out var msg) || !msg.TryGetProperty("content", out var parts) || parts.ValueKind != JsonValueKind.Array) return;
        foreach (var p in parts.EnumerateArray())
            if (Str(p, "tool_use_id") is { Length: > 0 } use && c.TaskCreates.Remove(use, out var i) && i < c.Details.Tasks.Count)
            { c.Details.Tasks[i].Id = id; return; }
    }

    /// The result of an Edit / Write: which file, and the lines its patch added and removed.
    static void EditResult(JsonElement r, Cache c)
    {
        if (!r.TryGetProperty("toolUseResult", out var res) || res.ValueKind != JsonValueKind.Object || Str(res, "filePath") is not { Length: > 0 } path) return;
        int added = 0, removed = 0;
        if (res.TryGetProperty("structuredPatch", out var patch) && patch.ValueKind == JsonValueKind.Array && patch.GetArrayLength() > 0)
        {
            foreach (var hunk in patch.EnumerateArray())
                if (hunk.TryGetProperty("lines", out var lines) && lines.ValueKind == JsonValueKind.Array)
                    foreach (var l in lines.EnumerateArray())
                    {
                        var s = l.ValueKind == JsonValueKind.String ? l.GetString() ?? "" : "";
                        if (s.StartsWith('+')) added++; else if (s.StartsWith('-')) removed++;
                    }
        }
        else if (Str(res, "type") == "create") added = Str(res, "content").Split('\n').Length;
        else return;   // a Read, or nothing changed
        c.Details.Edits.Add(new SessionDetails.FileEdit(Time(r) ?? DateTime.UtcNow, path, added, removed));
        if (c.Details.Edits.Count > 300) c.Details.Edits.RemoveRange(0, c.Details.Edits.Count - 300);
    }

    /// The contents of the last ``` fenced block in a message, without its fences.
    public static string? LastCodeBlock(string text)
    {
        var parts = text.Split("```");
        if (parts.Length < 3) return null;
        var block = parts[parts.Length % 2 == 1 ? parts.Length - 2 : parts.Length - 3];
        var lines = block.Split('\n').ToList();
        if (lines.Count > 0 && !lines[0].Contains(' ')) lines.RemoveAt(0);   // the language tag line
        var code = string.Join("\n", lines).Trim('\n', '\r');
        return code == "" ? null : code;
    }
}
