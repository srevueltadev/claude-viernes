using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Media;
using System.Runtime.InteropServices;
using System.Speech.Recognition;
using System.Speech.Synthesis;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Interop;

namespace ClaudeViernes;

// MARK: - Processes: who started whom

/// Parent processes, from a snapshot of every process (no admin rights needed).
public static class Ancestors
{
    /// The pids above `pid`, nearest first.
    public static List<int> Of(int pid, int max)
    {
        var parents = Snapshot();
        var chain = new List<int>();
        int p = pid;
        for (int i = 0; i < max && parents.TryGetValue(p, out var e) && e.parent > 4 && !chain.Contains(e.parent); i++)
        {
            p = e.parent;
            chain.Add(p);
        }
        return chain;
    }

    /// pid -> (parent pid, exe name).
    public static Dictionary<int, (int parent, string exe)> Snapshot()
    {
        var map = new Dictionary<int, (int, string)>();
        var snap = CreateToolhelp32Snapshot(2 /* TH32CS_SNAPPROCESS */, 0);
        if (snap == new IntPtr(-1)) return map;
        try
        {
            var e = new PROCESSENTRY32 { dwSize = (uint)Marshal.SizeOf<PROCESSENTRY32>() };
            if (!Process32First(snap, ref e)) return map;
            do map[(int)e.th32ProcessID] = ((int)e.th32ParentProcessID, e.szExeFile); while (Process32Next(snap, ref e));
        }
        finally { CloseHandle(snap); }
        return map;
    }

    /// Whether a pid is a running Claude Code (claude.exe, or node running it).
    public static bool IsClaude(int pid)
    {
        try
        {
            using var p = Process.GetProcessById(pid);
            return !p.HasExited && (p.ProcessName.Equals("claude", StringComparison.OrdinalIgnoreCase)
                                    || p.ProcessName.Equals("node", StringComparison.OrdinalIgnoreCase));
        }
        catch { return false; }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct PROCESSENTRY32
    {
        public uint dwSize, cntUsage, th32ProcessID;
        public IntPtr th32DefaultHeapID;
        public uint th32ModuleID, cntThreads, th32ParentProcessID;
        public int pcPriClassBase;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string szExeFile;
    }
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint pid);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "Process32FirstW")] static extern bool Process32First(IntPtr snap, ref PROCESSENTRY32 e);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "Process32NextW")] static extern bool Process32Next(IntPtr snap, ref PROCESSENTRY32 e);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
}

// MARK: - Focus: quiet for a while

/// Claude Viernes's own focus (tray menu, or Ctrl+Alt+Shift+F): no voice, sounds, notifications or popping
/// up until it ends. Windows' own quiet times (presentations, full-screen apps, Do not disturb) count too.
public static class Focus
{
    public static DateTime? Until;
    public static bool TimerOn => Until is DateTime u && u > DateTime.Now;
    public static bool IsOn => TimerOn || SystemQuiet;

    /// How long a focus lasts (registry FocusMinutes, default 25).
    public static int Minutes => int.TryParse(Settings.GetString("FocusMinutes", "25"), out var m) && m > 0 ? m : 25;

    static (DateTime at, bool quiet) cache;
    public static bool SystemQuiet
    {
        get
        {
            if (DateTime.UtcNow - cache.at < TimeSpan.FromSeconds(2)) return cache.quiet;
            bool quiet = SHQueryUserNotificationState(out int s) == 0 && s is 2 or 3 or 4 or 6;   // busy, D3D full screen, presenting, quiet time
            cache = (DateTime.UtcNow, quiet);
            return quiet;
        }
    }

    [DllImport("shell32.dll")] static extern int SHQueryUserNotificationState(out int state);
}

// MARK: - Sounds

public static class Sounds
{
    static readonly string Media = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "Media");

    public static void Waiting() => Play("Windows Notify System Generic.wav", SystemSounds.Asterisk);
    public static void Done() => Play("tada.wav", SystemSounds.Exclamation);

    static void Play(string file, SystemSound fallback)
    {
        try
        {
            var path = Path.Combine(Media, file);
            if (File.Exists(path)) { new SoundPlayer(path).Play(); return; }
        }
        catch { }
        fallback.Play();
    }
}

// MARK: - Global keyboard shortcuts

/// Ctrl+Alt+Shift plus a key, from any app: Y Yes, N No, . Stop, J jump to the session, F focus.
public sealed class HotKeys : IDisposable
{
    readonly HwndSource window;
    readonly Dictionary<int, Action> actions = new();
    int next = 1;
    const int WM_HOTKEY = 0x0312;
    const uint MOD_ALT = 1, MOD_CONTROL = 2, MOD_SHIFT = 4, MOD_NOREPEAT = 0x4000;

    public HotKeys()
    {
        window = new HwndSource(new HwndSourceParameters("ClaudeViernesHotKeys") { ParentWindow = new IntPtr(-3) /* message-only */ });
        window.AddHook((IntPtr h, int msg, IntPtr w, IntPtr l, ref bool handled) =>
        {
            if (msg == WM_HOTKEY && actions.TryGetValue(w.ToInt32(), out var a)) { handled = true; a(); }
            return IntPtr.Zero;
        });
    }

    /// false when another app already has that shortcut.
    public bool Register(uint vk, Action action)
    {
        int id = next++;
        if (!RegisterHotKey(window.Handle, id, MOD_CONTROL | MOD_ALT | MOD_SHIFT | MOD_NOREPEAT, vk)) return false;
        actions[id] = action;
        return true;
    }

    public void Clear()
    {
        foreach (var id in actions.Keys) UnregisterHotKey(window.Handle, id);
        actions.Clear();
    }

    public void Dispose() { Clear(); window.Dispose(); }

    [DllImport("user32.dll", SetLastError = true)] static extern bool RegisterHotKey(IntPtr hWnd, int id, uint mods, uint vk);
    [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr hWnd, int id);
}

// MARK: - Quick replies (the "/" page's ready-made messages)

public static class QuickReplies
{
    public static string File => Path.Combine(Paths.Bar, "replies.txt");

    /// One message per line in ~/.claude/claudebar/replies.txt (lines starting with # are notes).
    public static List<string> Load()
    {
        EnsureFile();
        try
        {
            return System.IO.File.ReadAllLines(File).Select(l => l.Trim()).Where(l => l != "" && !l.StartsWith('#'))
                .Take(12).Select(l => l.Length > 120 ? l[..120] : l).ToList();
        }
        catch { return new List<string>(); }
    }

    public static void EnsureFile()
    {
        if (System.IO.File.Exists(File)) return;
        try
        {
            Directory.CreateDirectory(Paths.Bar);
            System.IO.File.WriteAllText(File,
                "# Claude Viernes quick replies: one message per line, sent to Claude with one click\r\n" +
                "# from the \"/\" page. Lines starting with # are ignored.\r\n" +
                "continue\r\ncommit this\r\nrun the tests\r\nexplain what you changed\r\n");
        }
        catch { }
    }
}

// MARK: - Permission mode (Shift+Tab cycles it in Claude Code)

public static class PermissionMode
{
    static readonly string[] Cycle = { "default", "acceptEdits", "plan" };

    public static string Label(string mode) => mode switch
    {
        "default" => "Ask", "acceptEdits" => "Auto-edit", "plan" => "Plan", "bypassPermissions" => "Bypass", "" => "Mode", _ => mode,
    };

    /// What the mode will be after one Shift+Tab (a guess until the next hook says).
    public static string Next(string mode)
    {
        int i = Array.IndexOf(Cycle, mode);
        return i < 0 ? "default" : Cycle[(i + 1) % Cycle.Length];
    }
}

// MARK: - Opening files: the one Claude works on, and the diff of a turn

public static class EditorOpener
{
    static readonly string[] Editors = { "Code", "Cursor", "Windsurf", "Code - Insiders", "zed", "sublime_text", "notepad++" };

    /// Opens the file in: the editor you set (registry Editor: a command such as "code" or a full path),
    /// else the editor running Claude, else an editor that's open, else the file's default app.
    public static bool Open(string path, string? hostProcess)
    {
        if (!File.Exists(path)) return false;
        try
        {
            var chosen = Settings.GetString("Editor", "");
            if (chosen != "") { Start(chosen, path); return true; }
            var names = hostProcess != null && Editors.Contains(hostProcess, StringComparer.OrdinalIgnoreCase)
                ? new[] { hostProcess }.Concat(Editors) : Editors;
            foreach (var name in names)
                foreach (var p in Process.GetProcessesByName(name))
                    using (p)
                    {
                        string? exe = null;
                        try { exe = p.MainModule?.FileName; } catch { }
                        if (exe != null) { Start(exe, path); return true; }
                    }
            Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
            return true;
        }
        catch
        {
            try { Process.Start(new ProcessStartInfo("notepad.exe", Quote(path)) { UseShellExecute = false }); return true; }
            catch { return false; }
        }
    }

    static void Start(string editor, string path) =>
        Process.Start(new ProcessStartInfo(editor, Quote(path)) { UseShellExecute = true });

    static string Quote(string s) => "\"" + s + "\"";
}

public static class TurnDiff
{
    /// `git diff` of the files a turn changed (new files in full), saved as a .diff and opened in your
    /// editor. With no git (or no changes left) it opens the last file.
    public static void Open(List<string> files, string? hostProcess)
    {
        if (files.Count == 0) return;
        var last = files[^1];
        var ui = System.Threading.SynchronizationContext.Current;
        Task.Run(() =>
        {
            string diff = "", top = "";
            try
            {
                top = Run(Path.GetDirectoryName(last) ?? "", "rev-parse --show-toplevel").Trim();
                if (top != "")
                {
                    var unique = files.Distinct(StringComparer.OrdinalIgnoreCase).Select(f => "\"" + f + "\"");
                    var list = string.Join(" ", unique);
                    diff = Run(top, "diff HEAD -- " + list);
                    foreach (var f in Run(top, "ls-files --others --exclude-standard -- " + list).Split('\n', StringSplitOptions.RemoveEmptyEntries))
                        diff += Run(top, $"diff --no-index -- NUL \"{f.Trim()}\"");
                }
            }
            catch { }
            void Show()
            {
                if (diff == "") { EditorOpener.Open(last, hostProcess); return; }
                try
                {
                    var dir = Path.Combine(Path.GetTempPath(), "ClaudeViernes");
                    Directory.CreateDirectory(dir);
                    var name = top == "" ? "turn" : Path.GetFileName(top.TrimEnd('/', '\\'));
                    var outFile = Path.Combine(dir, $"{name}-last-turn.diff");
                    File.WriteAllText(outFile, diff);
                    EditorOpener.Open(outFile, hostProcess);
                }
                catch { EditorOpener.Open(last, hostProcess); }
            }
            if (ui != null) ui.Post(_ => Show(), null); else Show();
        });
    }

    static string Run(string dir, string args)
    {
        var psi = new ProcessStartInfo("git", $"-C \"{dir}\" {args}")
        {
            UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
        };
        using var p = Process.Start(psi)!;
        var output = p.StandardOutput.ReadToEnd();
        p.WaitForExit(10_000);
        return output;
    }
}

// MARK: - Voice: Claude Viernes says what's happening

public static class Voice
{
    public static bool Enabled { get => Settings.Get("Voice", false); set => Settings.Set("Voice", value); }

    /// "es" or "en": the phrases' language (default: Windows' own language).
    public static string Language
    {
        get => Settings.GetString("VoiceLanguage", (GetUserDefaultUILanguage() & 0x3FF) == 0x0A ? "es" : "en");
        set => Settings.SetString("VoiceLanguage", value);
    }
    public static bool Es => Language == "es";

    /// A voice's name, or "" for the best one installed for the language.
    public static string Choice { get => Settings.GetString("VoiceName", ""); set => Settings.SetString("VoiceName", value); }

    static SpeechSynthesizer? synth;
    static Action? finished;
    public static bool Speaking { get; private set; }
    public static event Action? FinishedSpeaking;

    static SpeechSynthesizer Synth()
    {
        if (synth != null) return synth;
        synth = new SpeechSynthesizer();
        synth.SetOutputToDefaultAudioDevice();
        synth.SpeakCompleted += (_, _) =>
        {
            Speaking = false;
            FinishedSpeaking?.Invoke();
            var f = finished; finished = null; f?.Invoke();
        };
        return synth;
    }

    /// Says it, cutting off whatever it was still saying, then calls `then` once done. Quiet while a
    /// focus is on (unless forced: an answer you asked for).
    public static void Say(string text, bool force = false, Action? then = null)
    {
        if (!force && (!Enabled || Focus.IsOn)) return;
        try
        {
            var s = Synth();
            finished = null;
            s.SpeakAsyncCancelAll();
            var voice = Choice != "" ? Voices().FirstOrDefault(v => v == Choice) : null;
            voice ??= Voices().FirstOrDefault();
            if (voice != null) s.SelectVoice(voice);
            finished = then;
            Speaking = true;
            s.SpeakAsync(text);
        }
        catch { Speaking = false; }
    }

    /// Installed voices for the language, the more natural first.
    public static List<string> Voices()
    {
        try
        {
            var favourites = Es ? new[] { "Helena", "Laura", "Sabina", "Pablo", "Raul" } : new[] { "Aria", "Jenny", "Zira", "David", "Mark" };
            return Synth().GetInstalledVoices().Where(v => v.Enabled && v.VoiceInfo.Culture.TwoLetterISOLanguageName == Language)
                .Select(v => v.VoiceInfo.Name)
                .OrderBy(n => { int i = Array.FindIndex(favourites, f => n.Contains(f)); return i < 0 ? 99 : i; })
                .ToList();
        }
        catch { return new List<string>(); }
    }

    /// Windows Settings → Time & language → Speech, where more voices are added.
    public static void OpenVoiceSettings()
    {
        try { Process.Start(new ProcessStartInfo("ms-settings:speech") { UseShellExecute = true }); } catch { }
    }

    // What it says

    /// "Claude needs you in syntra. It wants to run npm test."
    public static void NeedsYou(string project, string tool, string detail)
    {
        var file = Path.GetFileName(detail);
        var cmd = detail.StartsWith("$ ") ? detail[2..] : detail;
        var shortCmd = string.Join(" ", cmd.Split(' ').Take(6));
        var host = Uri.TryCreate(detail, UriKind.Absolute, out var u) ? u.Host : detail;
        string what = tool switch
        {
            "Bash" or "PowerShell" => Es ? $"ejecutar {shortCmd}" : $"run {shortCmd}",
            "Edit" or "MultiEdit" or "NotebookEdit" => Es ? $"editar {file}" : $"edit {file}",
            "Write" => Es ? $"crear {file}" : $"write {file}",
            "Read" => Es ? $"leer {file}" : $"read {file}",
            "WebFetch" => Es ? $"abrir {host}" : $"open {host}",
            "WebSearch" => Es ? "buscar en la web" : "search the web",
            "" => "",
            _ => (Es ? "usar " : "use ") + (tool.StartsWith("mcp__") ? tool[5..].Replace("__", " ") : tool),
        };
        var place = project == "" ? "" : Es ? $" en {project}" : $" in {project}";
        Say(Es ? $"Claude te necesita{place}." + (what == "" ? "" : $" Quiere {what}.")
               : $"Claude needs you{place}." + (what == "" ? "" : $" It wants to {what}."));
    }

    /// "Done in claude-viernes. 3 files changed."
    public static void Finished(string project, int? files)
    {
        var place = project == "" ? "" : Es ? $" en {project}" : $" in {project}";
        var text = Es ? $"Listo{place}." : $"Done{place}.";
        if (files is int n && n > 0)
            text += Es ? (n == 1 ? " Un archivo cambiado." : $" {n} archivos cambiados.") : (n == 1 ? " One file changed." : $" {n} files changed.");
        Say(text);
    }

    /// What Claude is doing now, to be said: "Now editing main.swift."
    public static string Activity(string tool, string detail)
    {
        var file = Path.GetFileName(detail);
        bool d = detail != "";
        return tool switch
        {
            "Edit" or "MultiEdit" or "NotebookEdit" or "Write" => Es ? $"Ahora está editando {(d ? file : "archivos")}." : $"Now editing {(d ? file : "files")}.",
            "Read" => Es ? $"Ahora está leyendo {(d ? file : "archivos")}." : $"Now reading {(d ? file : "files")}.",
            "Bash" or "PowerShell" => Es ? "Ahora está ejecutando un comando." : "Now running a command.",
            "Grep" or "Glob" => Es ? "Ahora está buscando en el código." : "Now searching the code.",
            "WebFetch" or "WebSearch" => Es ? "Ahora está buscando en la web." : "Now browsing the web.",
            "Task" or "Agent" => Es ? "Ahora tiene subagentes trabajando." : "Now running subagents.",
            "" => Es ? "Ahora está pensando." : "Now thinking.",
            _ => Es ? "Ahora está usando una herramienta." : "Now using a tool.",
        };
    }

    public static void Usage(int pct) =>
        Say(Es ? $"Ojo: llevas el {pct} por ciento del límite de cinco horas." : $"Heads up: {pct} percent of your five-hour limit is used.");

    public static void Test() =>
        Say(Es ? "Hola, soy Claude Viernes. Te aviso cuando Claude te necesite o termine."
               : "Hi, I'm Claude Viernes. I'll tell you when Claude needs you or finishes.", force: true);

    [DllImport("kernel32.dll")] static extern ushort GetUserDefaultUILanguage();
}

// MARK: - Listening: the assistant answers to its name ("Viernes, ¿cómo vas?")

/// Windows' own speech recognition (offline, no audio leaves the PC). Needs a speech recognizer for the
/// language: Settings → Time & language → Speech (or Language → the language → Speech).
public sealed class Listener : IDisposable
{
    public Action<string>? OnHeard;      // what it heard so far, while it listens (for the pill)
    public Action<string>? OnCommand;    // what you said after the name
    SpeechRecognitionEngine? engine;
    double freeUntil;                     // listening without the name until then (a conversation)
    public bool Running => engine != null;
    public string? Problem { get; private set; }

    public static string Name => Settings.GetString("AssistantName", "Viernes");

    public bool Start()
    {
        if (engine != null) return true;
        try
        {
            var want = Voice.Es ? "es" : "en";
            var info = SpeechRecognitionEngine.InstalledRecognizers()
                .OrderBy(r => r.Culture.TwoLetterISOLanguageName == want ? 0 : 1).FirstOrDefault();
            if (info == null) { Problem = "no speech recognizer installed"; return false; }
            if (info.Culture.TwoLetterISOLanguageName != want) Problem = $"no {(want == "es" ? "Spanish" : "English")} recognizer: using {info.Culture.Name}";
            var e = new SpeechRecognitionEngine(info);
            e.LoadGrammar(new DictationGrammar());
            e.SetInputToDefaultAudioDevice();
            e.SpeechHypothesized += (_, a) => { if (!Voice.Speaking && Wanted(a.Result.Text) is string t) OnHeard?.Invoke(t); };
            e.SpeechRecognized += (_, a) => Heard(a.Result.Text);
            e.RecognizeAsync(RecognizeMode.Multiple);
            engine = e;
            return true;
        }
        catch (Exception ex) { Problem = ex.Message; engine = null; return false; }
    }

    public void Stop()
    {
        try { engine?.RecognizeAsyncCancel(); engine?.Dispose(); } catch { }
        engine = null;
    }

    /// Listens a few seconds without the name, so the conversation goes on.
    public void ListenFreely(double seconds = 8) => freeUntil = StatusModel.Now() + seconds;

    string? Wanted(string text)
    {
        if (StatusModel.Now() < freeUntil) return text;
        return After(Name, text);
    }

    void Heard(string text)
    {
        if (Voice.Speaking) return;   // that's its own voice
        var said = Wanted(text);
        OnHeard?.Invoke("");
        if (said == null) return;
        freeUntil = 0;
        OnCommand?.Invoke(said.Trim());
    }

    /// What follows the name in what was heard, or null if the name wasn't said.
    public static string? After(string name, string text)
    {
        var plain = Fold(text);
        var n = Fold(name);
        int i = plain.IndexOf(n, StringComparison.Ordinal);
        if (i < 0) return null;
        // Same length after folding (accents only drop marks): cut the original there.
        var rest = text.Length == plain.Length ? text[(i + n.Length)..] : plain[(i + n.Length)..];
        return rest.TrimStart(' ', ',', '.', ':', ';', '!', '?', '¿', '¡');
    }

    public static string Fold(string s)
    {
        var d = s.ToLowerInvariant().Normalize(NormalizationForm.FormD);
        var b = new StringBuilder();
        foreach (var c in d) if (CharUnicodeInfo.GetUnicodeCategory(c) != UnicodeCategory.NonSpacingMark) b.Append(c);
        return b.ToString().Normalize(NormalizationForm.FormC);
    }

    public void Dispose() => Stop();
}

/// Plain keyword matching, no AI (the same as the Mac): a few questions it answers itself, yes / no while
/// Claude asks, stop; anything else is a message for Claude, typed into the session as you said it.
public abstract record Intent
{
    public sealed record Status : Intent;
    public sealed record Approve : Intent;
    public sealed record Deny : Intent;
    public sealed record Stop : Intent;
    public sealed record Context : Intent;
    public sealed record Usage : Intent;
    public sealed record ReadReply : Intent;
    public sealed record Sessions : Intent;
    public sealed record Send(string Message) : Intent;

    public static Intent Parse(string said, bool waiting = false)
    {
        var folded = new string(Listener.Fold(said).Select(c => char.IsLetterOrDigit(c) ? c : ' ').ToArray());
        var words = folded.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        var plain = string.Join(" ", words);
        bool Starts(params string[] l) => l.Any(x => plain.StartsWith(x + " ") || plain == x);
        bool Exactly(params string[] l) => l.Contains(plain);
        bool Has(params string[] l) => l.Any(x => plain.Contains(x));
        var message = said.Trim().Trim('.', ',', '!', '?', '¿', '¡').Trim();

        if (words.Length == 0) return new Status();
        foreach (var verb in new[] { "dile que", "dile", "pidele que", "pidele", "escribele que", "escribele", "tell it to", "tell claude to",
                                     "tell it", "tell claude", "ask it to", "ask claude to" })
        {
            if (!plain.StartsWith(verb + " ")) continue;
            int n = verb.Split(' ').Length;
            var rest = message.Split(' ', n + 1, StringSplitOptions.RemoveEmptyEntries);
            if (rest.Length > n) return new Send(rest[^1]);
        }
        if (waiting && words.Length <= 3)
        {
            if (Starts("si", "dale", "aprueba", "apruebalo", "permite", "permitelo", "acepta", "aceptalo", "ok", "okay",
                       "yes", "approve", "allow", "adelante", "hazlo")) return new Approve();
            if (Starts("no", "rechaza", "rechazalo", "deniega", "niega", "deny", "reject", "nope")) return new Deny();
        }
        if (Exactly("para", "parale", "alto", "frena", "stop", "cancela", "cancel") || Starts("detente", "deten", "detenlo")) return new Stop();
        if (Has("cuanto contexto", "contexto llevo", "contexto usado", "contexto queda", "how much context", "context left")) return new Context();
        if (Has("limite", "cuota", "cuanto uso", "uso del plan", "how much usage", "usage limit", "my limit")) return new Usage();
        if (Has("que dijo", "que respondio", "leeme", "ultima respuesta", "what did it say", "what did claude say", "read me")) return new ReadReply();
        if (Has("cuantas sesiones", "how many sessions")) return new Sessions();
        if (Has("como vas", "como va", "en que vas", "que haces", "que estas haciendo", "estado", "progreso",
                "how is it going", "hows it going", "how are you doing", "status")) return new Status();
        return new Send(message);
    }
}
