using System;
using System.Collections.Generic;
using System.Drawing;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Threading;
using WF = System.Windows.Forms;

namespace ClaudeViernes;

/// The app: tray icon and menu, the pill and its pages, notifications, sounds, voice, shortcuts, the
/// assistant, updates, and staying out of sight while Claude isn't running.
public sealed class TrayApp
{
    readonly Options opts;
    readonly StatusModel model = new();
    readonly TodayStats today = new();
    Sprites sprites = null!;
    Pill pill = null!;
    WF.NotifyIcon tray = null!;
    HotKeys? hotKeys;
    readonly Listener listener = new();
    readonly DispatcherTimer tickTimer = new() { Interval = TimeSpan.FromMilliseconds(400) };
    readonly DispatcherTimer frameTimer = new();
    readonly DispatcherTimer presenceTimer = new() { Interval = TimeSpan.FromSeconds(2) };
    readonly DispatcherTimer updateTimer = new() { Interval = TimeSpan.FromHours(3) };
    readonly DispatcherTimer focusTimer = new() { Interval = TimeSpan.FromSeconds(1) };
    bool asleep, hiddenByUser;
    double? goneSince;
    double lastStats = -1e9, lastSessions = -1e9, lastWork = -1e9;
    Updater.Release? pendingUpdate;
    bool updating;
    string? noteSession;                       // the session the last notification was about (a click jumps to it)
    HashSet<string>? knownWaiting;
    HashSet<string> knownDone = new();
    readonly HashSet<string> voiceTurns = new();   // sessions working on something you asked by voice: their answer is read out
    readonly List<string> focusDone = new();      // projects where Claude finished during a focus
    (string key, string mode, double at)? predictedMode;

    public TrayApp(Options o) => opts = o;

    static bool OnlyWithClaude { get => Settings.Get("OnlyWithClaude", true); set => Settings.Set("OnlyWithClaude", value); }
    static bool Notify { get => Settings.Get("Notifications", true); set => Settings.Set("Notifications", value); }
    static bool RunCommands { get => Settings.Get("RunCommands", false); set => Settings.Set("RunCommands", value); }
    static bool AutoShow { get => Settings.Get("AutoShow", true); set => Settings.Set("AutoShow", value); }
    static bool SoundWaiting { get => Settings.Get("SoundWaiting", true); set => Settings.Set("SoundWaiting", value); }
    static bool SoundDone { get => Settings.Get("SoundDone", false); set => Settings.Set("SoundDone", value); }
    static bool HotKeysOn { get => Settings.Get("HotKeys", true); set => Settings.Set("HotKeys", value); }
    static bool NightMode { get => Settings.Get("NightMode", true); set => Settings.Set("NightMode", value); }
    static bool AssistantOn { get => Settings.Get("Assistant", false); set => Settings.Set("Assistant", value); }
    string Dock => opts.Dock ?? Settings.GetString("Dock", "bottom");

    public int Run()
    {
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        sprites = Sprites.Load();
        pill = new Pill(sprites, Dock, opts.Expanded);
        var v = pill.View;
        v.OnJump = () => Host.Activate(model.FocusSession?.Id);
        v.OnPick = Pick;
        v.OnAnswer = Answer;
        v.OnStop = StopClaude;
        v.OnCompact = Compact;
        v.OnSubtitle = OpenSubtitle;
        v.OnSession = sid => Host.Activate(sid);
        v.OnAnswerSession = (sid, yes) => AnswerSession(sid, yes);
        v.OnPageChanged = p =>
        {
            if (p == Page.Commands) LoadCommands();
            if (p == Page.Sessions) { lastSessions = -1e9; }
            if (p == Page.Stats) { today.Refresh(5); lastStats = -1e9; }
        };
        BuildTray();

        model.MoodChanged += OnMood;
        tickTimer.Tick += (_, _) => { model.Tick(); TrackSessions(); UpdateTooltip(); };
        frameTimer.Interval = TimeSpan.FromSeconds(1 / sprites.Fps);
        frameTimer.Tick += (_, _) => Frame();
        presenceTimer.Tick += (_, _) => CheckForClaude();
        updateTimer.Tick += (_, _) => { if (Updater.Due) CheckForUpdate(manual: false); };
        focusTimer.Tick += (_, _) => { if (!Focus.TimerOn) EndFocus(); };

        model.Tick();
        bool present = opts.Always || !OnlyWithClaude || Presence.ClaudeRunning();
        if (present || opts.JustInstalled || opts.JustUpdated) Wake(); else Sleep();
        if (opts.Preview is string p) StartPreview(p);
        if (opts.JustInstalled) Greet();
        if (opts.JustUpdated) Note($"Claude Viernes {Updater.CurrentLabel}", "Updated. Thanks for keeping it fresh!");
        tickTimer.Start();
        presenceTimer.Start();
        updateTimer.Start();
        // First update check a minute and a half after starting, then at most once a day.
        var first = new DispatcherTimer { Interval = TimeSpan.FromSeconds(90) };
        first.Tick += (_, _) => { first.Stop(); if (Updater.Due) CheckForUpdate(manual: false); };
        first.Start();
        SetUpHotKeys();
        SetUpListener();

        app.Run();
        hotKeys?.Dispose();
        listener.Dispose();
        tray.Visible = false;
        tray.Dispose();
        return 0;
    }

    void Frame()
    {
        var sc = model.Scene();
        var v = pill.View;
        v.Show(sc);
        double now = StatusModel.Now();
        // Twice a second is plenty for what reads files: tasks, context, the subtitle's file.
        if (now - lastWork > 0.5)
        {
            lastWork = now;
            var ctx = model.Previewing ? null : model.FocusContextPct();
            v.SetContext(ctx);
            if (v.Expanded && v.Page == Page.Status)
            {
                bool working = model.Mood == Mood.Working && !model.Previewing;
                var focus = model.FocusSession;
                var progress = working ? model.Details(focus?.Id)?.TaskProgress : null;
                double? compact = model.Mood is Mood.Idle or Mood.Done && ctx is double c && c >= 80 ? c : null;
                v.SetWork(working, progress, compact);
                bool diff = model.TurnFiles() != null;
                bool file = !diff && model.FileToOpen() != null;
                v.SetSubtitleLink(diff || file, diff ? "Open this turn's changes (git diff)" : "Open the file");
            }
            else if (model.Previewing) v.SetWork(false, null, null);
        }
        if (v.Expanded && v.Page == Page.Sessions && now - lastSessions > 1)
        {
            lastSessions = now;
            v.SetSessions(model.SessionChips());
        }
        if (v.Expanded && v.Page == Page.Stats)
        {
            today.Refresh(15);
            if (now - lastStats > 1)
            {
                lastStats = now;
                var sid = model.FocusSession?.Id;
                v.SetStats(Usage.Latest(), Context.Of(sid, model.Details(sid)), today.Current);
            }
        }
    }

    // MARK: Claude coming and going

    void CheckForClaude()
    {
        if (opts.Always || !OnlyWithClaude || Presence.ClaudeRunning())
        {
            goneSince = null;
            if (asleep) Wake();
        }
        else if (!asleep)
        {
            // Wait a moment, so quitting and restarting Claude doesn't make it flicker.
            double now = StatusModel.Now();
            if (goneSince is double g) { if (now - g >= 3) Sleep(); }
            else goneSince = now;
        }
    }

    void Sleep()
    {
        asleep = true;
        goneSince = null;
        pill.Hide();
        tray.Visible = false;
        frameTimer.Stop();
        UpdateListening();
    }

    void Wake()
    {
        asleep = false;
        tray.Visible = true;
        pill.View.Show(model.Scene());
        if (!hiddenByUser) pill.Show();
        frameTimer.Start();
        UpdateListening();
    }

    void OnMood(Mood m)
    {
        bool quiet = Focus.IsOn;
        // A status change brings it back (unless you'd rather it didn't pop up).
        if (hiddenByUser && m != Mood.Idle && AutoShow && !quiet) { hiddenByUser = false; if (!asleep) pill.Show(); }
        pill.MoodChanged(m, popUp: AutoShow && !(quiet && m == Mood.Done));
        if (asleep || model.Previewing || quiet) return;
        if (m == Mood.Waiting && SoundWaiting) Sounds.Waiting();
        if (m == Mood.Done && SoundDone) Sounds.Done();
    }

    /// A tray notification. With a session: a click on it jumps there.
    void Note(string title, string text, string? sid = null)
    {
        noteSession = sid;
        tray.ShowBalloonTip(5000, title, text.Length > 250 ? text[..250] : text, WF.ToolTipIcon.None);
    }

    void Greet()
    {
        Note("Claude Viernes is ready", "It shows up whenever Claude is running. Hover it to open, drag it anywhere, or right-click this icon for options.");
        pill.Peek(5);
    }

    void UpdateTooltip()
    {
        var text = "Claude Viernes: " + model.Scene().Title.TrimEnd('.');
        if (Focus.TimerOn && Focus.Until is DateTime u) text += $" · focus {(int)Math.Ceiling((u - DateTime.Now).TotalMinutes)}m";
        tray.Text = text.Length > 63 ? text[..63] : text;
    }

    // MARK: Notifications and voice, per session

    /// Notifies when a session finishes, or starts asking in a window you're not looking at, says it out
    /// loud if the voice is on, and warns once per 5-hour window at 90% used.
    void TrackSessions()
    {
        var waitingNow = model.Waiting.Select(s => s.Id).ToHashSet();
        var doneNow = model.Done.Select(s => s.Id).ToHashSet();
        var known = knownWaiting;
        var knownD = knownDone;
        knownWaiting = waitingNow;
        knownDone = doneNow;
        if (known == null || model.Previewing) return;   // just started: what's already there isn't news
        bool quiet = Focus.IsOn;
        if (Focus.TimerOn) focusDone.AddRange(doneNow.Except(knownD).Select(StatusModel.Project));
        foreach (var sid in waitingNow.Except(known))
        {
            var s = model.Sessions.FirstOrDefault(x => x.Id == sid);
            if (s == null) continue;
            var project = StatusModel.Project(sid);
            // A turn you started by voice: ask out loud, and listen for "sí" / "no".
            if (voiceTurns.Contains(sid))
            {
                var ask = StatusModel.PermissionLabel(s.Tool, s.Detail).Replace("$ ", "");
                Voice.Say(Voice.Es ? $"Claude pide permiso para: {ask}. ¿Le digo que sí?" : $"Claude asks to: {ask}. Shall I allow it?",
                          force: true, then: () => listener.ListenFreely(10));
                continue;
            }
            Voice.NeedsYou(project, s.Tool, s.Detail);
            if (!Notify || quiet || asleep || Host.LookingAt(sid)) continue;
            var what = s.Tool == "" ? "Claude is asking for permission" : "Allow? " + StatusModel.PermissionLabel(s.Tool, s.Detail);
            Note(project == "" ? "Claude needs you" : $"Claude needs you · {project}", what + (HotKeysOn ? "\nCtrl+Alt+Shift+Y: Yes · N: No" : ""), sid);
        }
        // A turn you started by voice: read Claude's answer out, then listen for what you say next.
        var readOut = doneNow.Except(knownD).Where(voiceTurns.Contains).ToList();
        foreach (var sid in readOut)
        {
            voiceTurns.Remove(sid);
            var reply = model.Details(sid)?.LastText ?? "";
            Voice.Say(reply == "" ? (Voice.Es ? "Claude terminó." : "Claude is done.") : StatusModel.OneLine(reply, 700),
                      force: true, then: () => listener.ListenFreely(10));
        }
        foreach (var sid in doneNow.Except(knownD))
        {
            var s = model.Sessions.FirstOrDefault(x => x.Id == sid);
            if (s == null) continue;
            var project = StatusModel.Project(sid);
            // Notified always, with Claude's own words (the first line of its reply) if it said anything this turn.
            if (Notify && !quiet && !asleep)
            {
                var d = model.Details(sid);
                bool said = d?.LastTextAt is DateTime at && new DateTimeOffset(at, TimeSpan.Zero).ToUnixTimeSeconds() >= s.WorkStart - 1;
                var line = said ? d!.LastText.Split('\n').Select(l => StatusModel.OneLine(l, 140)).FirstOrDefault(l => l != "") : null;
                Note(project == "" ? "Claude is done" : $"Claude is done · {project}", line == null ? model.TurnSummary(s) : $"{model.TurnSummary(s)}\n{line}", sid);
            }
            // Said out loud only when you're elsewhere and its answer isn't being read out.
            if (!Host.LookingAt(sid) && !readOut.Contains(sid)) Voice.Finished(project, model.FilesChanged(s));
        }
        // The 5-hour limit: once per window, at 90%.
        if (model.AccountUsage() is { FiveHour: double pct, FiveReset: double reset } && pct >= 90
            && Settings.GetString("UsageAlertReset", "") != reset.ToString())
        {
            Settings.SetString("UsageAlertReset", reset.ToString());
            if (Notify && !quiet) Note($"5-hour limit {Math.Round(pct)}% used", $"It resets in {Usage.ResetIn(reset)}.");
            Voice.Usage((int)Math.Round(pct));
        }
    }

    // MARK: Commands and answers

    void LoadCommands()
    {
        var sid = CommandSession();
        var meta = sid == null ? Array.Empty<string>() : StatusModel.Meta(sid);
        var project = meta.Length > 6 ? meta[6].Split(' ', StringSplitOptions.RemoveEmptyEntries) : Array.Empty<string>();
        var host = Host.Find(sid);
        bool noTerminal = host != IntPtr.Zero && Keyboard.NoTerminal(Keyboard.ProcessName(host), meta);
        // Copy buttons, the mode button, your recent commands, your quick replies, the models, then every command.
        var list = CommandCatalog.Load(noTerminal, project);
        int afterRecent = list.FindIndex(c => !c.Recent);
        if (afterRecent < 0) afterRecent = list.Count;
        list.InsertRange(afterRecent, QuickReplies.Load().Select(r => new SlashCommand(r, CommandKind.Reply)));
        var details = model.Details(sid);
        var family = details == null ? "" : SessionDetails.PrettyModel(details.Model).ToLowerInvariant();
        int afterReplies = list.FindIndex(c => !c.Recent && c.Kind != CommandKind.Reply);
        if (afterReplies < 0) afterReplies = list.Count;
        list.InsertRange(afterReplies, new[] { "opus", "sonnet", "haiku" }.Select(m => new SlashCommand(m, CommandKind.Model, Current: family.StartsWith(m))));
        var head = new List<SlashCommand>();
        if (!noTerminal) head.Add(new SlashCommand(CurrentMode(meta), CommandKind.Mode));
        if (details?.LastText is { Length: > 0 }) head.Add(new SlashCommand("reply", CommandKind.Copy));
        if (details?.LastCode is { Length: > 0 }) head.Add(new SlashCommand("code", CommandKind.Copy));
        list.InsertRange(0, head);
        pill.View.SetCommands(list);
    }

    /// The session commands go to: the one whose window you're in, else the one the pill is about.
    string? CommandSession()
    {
        foreach (var s in model.Sessions.OrderByDescending(s => s.Updated))
            if (Host.LookingAt(s.Id)) return s.Id;
        return model.FocusSession?.Id;
    }

    /// A click on the "/" page: a slash command (typed, and run if that's on), a quick reply or model
    /// (sent), a copy button, or the mode button (Shift+Tab).
    void Pick(SlashCommand cmd)
    {
        switch (cmd.Kind)
        {
            case CommandKind.Reply: Deliver(cmd.Name, true); break;
            case CommandKind.Model: Deliver("/model " + cmd.Name, true); break;
            case CommandKind.Mode: CycleMode(); break;
            case CommandKind.Copy:
                var d = model.Details(CommandSession());
                var text = cmd.Name == "code" ? d?.LastCode ?? "" : d?.LastText ?? "";
                if (text == "") { pill.View.Toast("Nothing to copy yet"); return; }
                try { Clipboard.SetText(text); } catch { pill.View.Toast("Couldn't use the clipboard. Try again"); return; }
                pill.View.Toast($"Copied {(cmd.Name == "code" ? "the code" : "Claude's reply")} ({text.Length} characters)");
                break;
            default: Deliver("/" + cmd.Name, RunCommands); break;
        }
    }

    /// Types text into the app running Claude (bringing it forward first), and Enter if `run`.
    void Deliver(string text, bool run, string? sid = null, bool preferFront = true)
    {
        Keyboard.WithTarget(sid ?? CommandSession(), (_, app) =>
        {
            Keyboard.Type(text);
            if (run) Task.Delay(150).ContinueWith(_ => Keyboard.Press(Keyboard.Enter));
            pill.View.Toast(run ? $"Sent {text}" : $"Typed {text}. Press Enter to run it");
        }, () => pill.View.Toast("No Claude window found. Start Claude first"), preferFront);
    }

    /// Shift+Tab in the session: Claude Code goes to its next permission mode (ask, auto-edit, plan).
    void CycleMode()
    {
        var sid = CommandSession();
        var meta = sid == null ? Array.Empty<string>() : StatusModel.Meta(sid);
        var now = CurrentMode(meta);
        Keyboard.WithTarget(sid, (_, _) =>
        {
            Keyboard.ShiftTab();
            var next = PermissionMode.Next(now);
            predictedMode = (meta.FirstOrDefault() ?? "", next, StatusModel.Now());
            pill.View.Toast($"Mode: {PermissionMode.Label(next)}");
            LoadCommands();
        }, () => pill.View.Toast("No Claude window found. Start Claude first"));
    }

    /// The session's permission mode: the hook's, or what a Shift+Tab just switched it to.
    string CurrentMode(string[] meta)
    {
        if (predictedMode is { } p && p.key == (meta.FirstOrDefault() ?? "") && StatusModel.Now() - p.at < 120) return p.mode;
        return StatusModel.PermissionModeOf(meta);
    }

    /// Answers the permission prompt of the waiting session: Enter approves, Esc rejects.
    void Answer(bool approve)
    {
        var sid = model.Waiting.OrderByDescending(s => s.Updated).FirstOrDefault()?.Id;
        if (sid != null) AnswerSession(sid, approve);
    }

    void AnswerSession(string sid, bool approve)
    {
        if (!model.Waiting.Any(s => s.Id == sid)) { System.Media.SystemSounds.Beep.Play(); return; }
        Keyboard.WithTarget(sid, (_, _) => Keyboard.Press(approve ? Keyboard.Enter : Keyboard.Escape),
            () => Note("Claude Viernes", "Couldn't find the Claude window that's asking."), preferFront: false);
    }

    /// ⏹ (confirmed on the pill): Esc in the working session interrupts Claude, as if you'd pressed it.
    void StopClaude()
    {
        var sid = model.Working.OrderByDescending(s => s.Updated).FirstOrDefault()?.Id;
        if (sid == null) { System.Media.SystemSounds.Beep.Play(); return; }
        Keyboard.WithTarget(sid, (_, _) => Keyboard.Press(Keyboard.Escape),
            () => Note("Claude Viernes", "Couldn't find the Claude window that's working."), preferFront: false);
    }

    /// /compact and Enter in the session the pill is about.
    void Compact()
    {
        if (model.FocusSession?.Id is string sid) Deliver("/compact", true, sid, preferFront: false);
    }

    /// The subtitle clicked: a finished turn's diff, or the file Claude is on.
    void OpenSubtitle()
    {
        var sid = model.FocusSession?.Id;
        if (model.TurnFiles() is { } files) { TurnDiff.Open(files, Host.ProcessOf(sid)); return; }
        if (model.FileToOpen() is string f && !EditorOpener.Open(f, Host.ProcessOf(sid))) System.Media.SystemSounds.Beep.Play();
    }

    // MARK: Keyboard shortcuts

    /// Ctrl+Alt+Shift + Y Yes, N No, . Stop, J jump to the session, F focus: from any app.
    void SetUpHotKeys()
    {
        try
        {
            hotKeys ??= new HotKeys();
            hotKeys.Clear();
            if (!HotKeysOn) return;
            var failed = new List<string>();
            void Add(uint vk, string name, Action a) { if (!hotKeys.Register(vk, a)) failed.Add(name); }
            Add('Y', "Y", () => { if (model.Mood == Mood.Waiting) Answer(true); else System.Media.SystemSounds.Beep.Play(); });
            Add('N', "N", () => { if (model.Mood == Mood.Waiting) Answer(false); else System.Media.SystemSounds.Beep.Play(); });
            Add(0xBE /* VK_OEM_PERIOD */, ".", StopClaude);
            Add('J', "J", () => Host.Activate(model.FocusSession?.Id));
            Add('F', "F", ToggleFocus);
            if (failed.Count > 0) Note("Some shortcuts are taken", $"Another app already uses Ctrl+Alt+Shift+{string.Join(", ", failed)}.");
        }
        catch { }
    }

    // MARK: Focus

    void ToggleFocus() { if (Focus.TimerOn) EndFocus(); else StartFocus(); }

    void StartFocus()
    {
        Focus.Until = DateTime.Now.AddMinutes(Focus.Minutes);
        focusDone.Clear();
        focusTimer.Start();
        pill.View.Toast($"Focus: {Focus.Minutes} min with no voice, sounds or pop-ups");
        tray.ShowBalloonTip(3000, "Focus on", $"{Focus.Minutes} minutes with no voice, sounds, notifications or pop-ups.", WF.ToolTipIcon.None);
    }

    void EndFocus()
    {
        focusTimer.Stop();
        bool was = Focus.Until != null;
        Focus.Until = null;
        if (!was) return;
        var es = Voice.Es;
        var summary = FocusSummary(es);
        Note(es ? "Fin del foco" : "Focus is over", summary);
        Voice.Say((es ? "Fin del foco. " : "Focus is over. ") + summary, force: Voice.Enabled);
    }

    /// "Claude finished 2 tasks, in claude-viernes and api. A session needs you."
    string FocusSummary(bool es)
    {
        var parts = new List<string>();
        int n = focusDone.Count;
        if (n > 0)
        {
            var places = string.Join(", ", focusDone.Where(p => p != "").Distinct().OrderBy(p => p));
            var where = places == "" ? "" : es ? $", en {places}" : $", in {places}";
            parts.Add(es ? $"Claude terminó {(n == 1 ? "una tarea" : $"{n} tareas")}{where}." : $"Claude finished {(n == 1 ? "a task" : $"{n} tasks")}{where}.");
        }
        int w = model.Waiting.Count();
        if (w > 0) parts.Add(es ? (w == 1 ? "Una sesión te necesita." : $"{w} sesiones te necesitan.") : (w == 1 ? "A session needs you." : $"{w} sessions need you."));
        if (parts.Count == 0) parts.Add(es ? "No pasó nada, todo tranquilo." : "Nothing happened meanwhile.");
        return string.Join(" ", parts);
    }

    // MARK: The assistant: answers to its name

    void SetUpListener()
    {
        listener.OnHeard = heard => pill.Dispatcher.BeginInvoke(() => model.Listening = heard == "" ? null : heard);
        listener.OnCommand = said => pill.Dispatcher.BeginInvoke(() => { model.Listening = null; HandleAssistant(said); });
        UpdateListening();
    }

    /// Listening for the name only while it's on and Claude is around.
    void UpdateListening()
    {
        if (AssistantOn && !asleep) listener.Start(); else { listener.Stop(); model.Listening = null; }
    }

    void ToggleAssistant(bool on)
    {
        AssistantOn = on;
        UpdateListening();
        if (!on) return;
        var es = Voice.Es;
        if (!listener.Running)
        {
            Note("The assistant can't listen", (listener.Problem ?? "") + "\nAdd speech recognition in Windows Settings → Time & language → Speech.");
            AssistantOn = false;
            return;
        }
        if (listener.Problem != null) Note("Assistant", listener.Problem);
        Voice.Say(es ? $"Hola, soy {Listener.Name}. Llámame por mi nombre." : $"Hi, I'm {Listener.Name}. Call me by my name.", force: true);
    }

    /// What the assistant does with what you said after its name.
    void HandleAssistant(string said)
    {
        var es = Voice.Es;
        void Say(string s) => Voice.Say(s, force: true, then: () => listener.ListenFreely());
        switch (Intent.Parse(said, model.Mood == Mood.Waiting))
        {
            case Intent.Status: Say(StatusSpeech()); break;
            case Intent.Approve:
                if (model.Mood != Mood.Waiting) { Say(es ? "No hay nada que aprobar." : "Nothing to approve."); return; }
                Answer(true); Say(es ? "Aprobado." : "Approved."); break;
            case Intent.Deny:
                if (model.Mood != Mood.Waiting) { Say(es ? "No hay nada que rechazar." : "Nothing to deny."); return; }
                Answer(false); Say(es ? "Rechazado." : "Denied."); break;
            case Intent.Stop:
                if (!model.Working.Any()) { Say(es ? "Claude no está trabajando." : "Claude isn't working."); return; }
                StopClaude(); Say(es ? "Detenido." : "Stopped."); break;
            case Intent.Context:
                if (model.FocusContextPct() is double p) Say(es ? $"Llevas el {(int)p} por ciento del contexto." : $"{(int)p} percent of the context is used.");
                else Say(es ? "No sé cuánto contexto llevas." : "I don't know the context yet.");
                break;
            case Intent.Usage:
                if (model.AccountUsage() is { FiveHour: double f } u)
                {
                    var text = es ? $"Llevas el {(int)f} por ciento del límite de cinco horas" : $"{(int)f} percent of the five-hour limit is used";
                    if (u.Week is double wk) text += es ? $", y el {(int)wk} por ciento de la semana." : $", and {(int)wk} percent of the week.";
                    Say(text);
                }
                else Say(es ? "No tengo datos del plan todavía." : "No plan usage yet.");
                break;
            case Intent.ReadReply:
                var reply = model.Details(model.FocusSession?.Id)?.LastText ?? "";
                Say(reply == "" ? (es ? "Claude no ha dicho nada todavía." : "Claude hasn't said anything yet.") : StatusModel.OneLine(reply, 400));
                break;
            case Intent.Sessions:
                int n = model.Sessions.Count, w = model.Waiting.Count();
                Say(es ? $"Hay {n} {(n == 1 ? "sesión" : "sesiones")}{(w > 0 ? $", y {w} te {(w == 1 ? "necesita" : "necesitan")}" : "")}."
                       : $"{n} session{(n == 1 ? "" : "s")}{(w > 0 ? $", {w} need you" : "")}.");
                break;
            case Intent.Send send:
                if (model.FocusSession?.Id is not string sid) { Say(es ? "No hay ninguna sesión de Claude abierta." : "No Claude session is open."); return; }
                Deliver(send.Message, true, sid, preferFront: false);
                voiceTurns.Add(sid);   // when Claude answers, read it out
                Voice.Say(es ? "Se lo digo." : "Telling Claude.", force: true);
                break;
        }
    }

    /// "Working in claude-viernes for 5 minutes. Task 2 of 5: adding the stop button. Now editing main.cs."
    string StatusSpeech()
    {
        var es = Voice.Es;
        var sid = model.FocusSession?.Id;
        var project = sid == null ? "" : StatusModel.Project(sid);
        var place = project == "" ? "" : es ? $" en {project}" : $" in {project}";
        switch (model.Mood)
        {
            case Mood.Waiting:
            {
                var s = model.Waiting.OrderByDescending(x => x.Updated).First();
                var what = StatusModel.PermissionLabel(s.Tool, s.Detail).Replace("$ ", "");
                return es ? $"Claude te necesita{place}. Pide permiso para: {what}." : $"Claude needs you{place}. It asks to: {what}.";
            }
            case Mood.Done:
            {
                var s = model.Done.OrderByDescending(x => x.Since).First();
                var files = model.FilesChanged(s);
                var n = files is int f ? (es ? $" Cambió {f} {(f == 1 ? "archivo" : "archivos")}." : $" It changed {f} file{(f == 1 ? "" : "s")}.") : "";
                return (es ? $"Terminó{place}." : $"It's done{place}.") + n;
            }
            case Mood.Working:
            {
                var s = model.Working.OrderByDescending(x => x.Updated).First();
                int mins = (int)(Math.Max(0, StatusModel.Epoch() - s.WorkStart) / 60);
                var text = es ? $"Trabajando{place} hace {(mins < 1 ? "menos de un minuto" : mins == 1 ? "un minuto" : $"{mins} minutos")}."
                              : $"Working{place} for {(mins < 1 ? "less than a minute" : mins == 1 ? "a minute" : $"{mins} minutes")}.";
                if (model.Details(s.Id)?.TaskProgress is { } p)
                    text += es ? $" Tarea {p.Done + 1} de {p.Total}: {p.Current}." : $" Task {p.Done + 1} of {p.Total}: {p.Current}.";
                return text + " " + Voice.Activity(s.Tool, s.Detail);
            }
            default:
                return es ? "Todo listo. Claude está esperando tu mensaje." : "All set. Claude is waiting for your prompt.";
        }
    }

    // MARK: Updates

    async void CheckForUpdate(bool manual)
    {
        try
        {
            var r = await Updater.CheckAsync();
            Updater.MarkChecked();
            if (r != null)
            {
                pendingUpdate = r;
                if (manual) UpdateNow();
                else if (Settings.GetString("NotifiedVersion", "") != r.Tag)
                {
                    Settings.SetString("NotifiedVersion", r.Tag);
                    Note($"Claude Viernes {r.Version} is available", "Click here to update, or use the tray icon's menu.");
                }
            }
            else if (manual)
                MessageBox.Show($"Claude Viernes is up to date (version {Updater.CurrentLabel}).", "Claude Viernes");
        }
        catch (Exception e)
        {
            if (manual) MessageBox.Show("Couldn't check for updates:\n\n" + e.Message, "Claude Viernes");
        }
    }

    async void UpdateNow()
    {
        if (pendingUpdate is not Updater.Release r || updating) return;
        var answer = MessageBox.Show(
            $"Update Claude Viernes to {r.Version}?\n\nIt downloads the new ClaudeViernes.exe ({r.Size / 1_000_000} MB) from GitHub, checks it, and restarts.",
            "Claude Viernes", MessageBoxButton.YesNo, MessageBoxImage.Question);
        if (answer != MessageBoxResult.Yes) return;
        updating = true;
        try
        {
            Note("Updating Claude Viernes", $"Downloading version {r.Version}…");
            var path = await Updater.DownloadAsync(r);
            Updater.Install(path);   // the new copy replaces this one and restarts
            Quit();
        }
        catch (Exception e)
        {
            updating = false;
            MessageBox.Show("Couldn't update:\n\n" + e.Message, "Claude Viernes");
        }
    }

    // MARK: Tray icon and menu

    void BuildTray()
    {
        tray = new WF.NotifyIcon { Icon = TrayIcon(), Text = "Claude Viernes", Visible = false };
        var menu = new WF.ContextMenuStrip();
        var status = new WF.ToolStripMenuItem("Ready") { Enabled = false };
        menu.Items.Add(status);
        var update = new WF.ToolStripMenuItem("Update Claude Viernes…", null, (_, _) => UpdateNow()) { Visible = false };
        menu.Items.Add(update);
        menu.Items.Add(new WF.ToolStripSeparator());

        var show = new WF.ToolStripMenuItem("Hide Claude Viernes", null, (_, _) => ToggleHidden());
        menu.Items.Add(show);
        var position = new WF.ToolStripMenuItem("Position");
        var bottom = new WF.ToolStripMenuItem("Above the taskbar", null, (_, _) => SetDock("bottom"));
        var top = new WF.ToolStripMenuItem("Top of the screen", null, (_, _) => SetDock("top"));
        var custom = new WF.ToolStripMenuItem("Where I dragged it") { Enabled = false };
        position.DropDownItems.Add(bottom);
        position.DropDownItems.Add(top);
        position.DropDownItems.Add(custom);
        menu.Items.Add(position);
        var only = Toggle(menu, "Only while Claude is running", () => OnlyWithClaude, v => { OnlyWithClaude = v; CheckForClaude(); });
        var auto = Toggle(menu, "Pop up when status changes", () => AutoShow, v => AutoShow = v);
        var run = Toggle(menu, "Run slash commands right away", () => RunCommands, v => RunCommands = v);
        var night = Toggle(menu, "Sleep at night (11 pm – 6 am)", () => NightMode, v => NightMode = v);
        var login = Toggle(menu, "Start when I log in", () => Settings.Get("StartAtLogin", true),
                           v => { Settings.Set("StartAtLogin", v); Setup.SetStartAtLogin(v); });
        menu.Items.Add(new WF.ToolStripSeparator());

        // Getting told
        var notify = Toggle(menu, "Notify when Claude needs you or finishes elsewhere", () => Notify, v => Notify = v);
        var sw = Toggle(menu, "Sound when Claude needs you", () => SoundWaiting, v => { SoundWaiting = v; if (v) Sounds.Waiting(); });
        var sd = Toggle(menu, "Sound when Claude finishes", () => SoundDone, v => { SoundDone = v; if (v) Sounds.Done(); });
        var hk = Toggle(menu, "Shortcuts: Ctrl+Alt+Shift + Y Yes · N No · . Stop · J Jump · F Focus", () => HotKeysOn, v => { HotKeysOn = v; SetUpHotKeys(); });
        var focus = new WF.ToolStripMenuItem("Focus", null, (_, _) => ToggleFocus());
        menu.Items.Add(focus);
        var voice = new WF.ToolStripMenuItem("Voice");
        menu.Items.Add(voice);
        var asst = Toggle(menu, $"Assistant: answers to “{Listener.Name}”", () => AssistantOn, ToggleAssistant);
        menu.Items.Add("Edit Quick Replies…", null, (_, _) =>
        {
            QuickReplies.EnsureFile();
            try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(QuickReplies.File) { UseShellExecute = true }); }
            catch { System.Diagnostics.Process.Start("notepad.exe", "\"" + QuickReplies.File + "\""); }
        });
        menu.Items.Add(new WF.ToolStripSeparator());

        var preview = new WF.ToolStripMenuItem("Preview animation");
        foreach (var (label, key) in new[] { ("Working", "working"), ("Reading", "read"), ("Writing", "write"), ("Needs you", "waiting"),
                                             ("Oops: a command failed", "oops"), ("Coffee break (10+ min)", "coffee"),
                                             ("Done", "done"), ("Done: push", "done-push"), ("Done: tests", "done-tests") })
            preview.DropDownItems.Add(label, null, (_, _) => StartPreview(key));
        menu.Items.Add(preview);
        menu.Items.Add(new WF.ToolStripSeparator());

        menu.Items.Add("Check for Updates…", null, (_, _) => CheckForUpdate(manual: true));
        var autoUpdate = Toggle(menu, "Check for updates automatically", () => Settings.Get("CheckForUpdates", true), v => Settings.Set("CheckForUpdates", v));
        var connect = new WF.ToolStripMenuItem("Connect to Claude Code", null, (_, _) => ToggleConnect());
        menu.Items.Add(connect);
        menu.Items.Add("Uninstall Claude Viernes…", null, (_, _) => Uninstall());
        menu.Items.Add($"Quit Claude Viernes ({Updater.CurrentLabel})", null, (_, _) => Quit());

        menu.Opening += (_, _) =>
        {
            var sc = model.Scene();
            status.Text = $"{sc.Title.TrimEnd('.')}: {sc.Subtitle}";
            update.Visible = pendingUpdate != null;
            update.Text = pendingUpdate is Updater.Release r ? $"Update to {r.Version}…" : "";
            show.Text = hiddenByUser ? "Show Claude Viernes" : "Hide Claude Viernes";
            bottom.Checked = pill.Dock == "bottom";
            top.Checked = pill.Dock == "top";
            custom.Visible = custom.Checked = pill.Dock == "custom";
            only.Checked = OnlyWithClaude;
            auto.Checked = AutoShow;
            run.Checked = RunCommands;
            night.Checked = NightMode;
            notify.Checked = Notify;
            sw.Checked = SoundWaiting;
            sd.Checked = SoundDone;
            hk.Checked = HotKeysOn;
            asst.Checked = AssistantOn;
            login.Checked = Settings.Get("StartAtLogin", true);
            autoUpdate.Checked = Settings.Get("CheckForUpdates", true);
            connect.Text = Setup.Connected ? "Disconnect from Claude Code" : "Connect to Claude Code";
            if (Focus.TimerOn && Focus.Until is DateTime u)
            {
                var left = u - DateTime.Now;
                focus.Text = $"Focus: {(int)left.TotalMinutes}:{left.Seconds:00} left (click to end)";
                focus.Checked = true;
            }
            else { focus.Text = $"Focus for {Focus.Minutes} min: no voice, sounds or pop-ups"; focus.Checked = false; }
            BuildVoiceMenu(voice);
        };
        tray.ContextMenuStrip = menu;
        tray.MouseClick += (_, e) =>
        {
            if (e.Button != WF.MouseButtons.Left) return;
            if (hiddenByUser) ToggleHidden();
            pill.Peek(4);
        };
        tray.BalloonTipClicked += (_, _) =>
        {
            if (noteSession is string sid) { Host.Activate(sid); noteSession = null; }
            else if (pendingUpdate != null) UpdateNow();
        };
    }

    /// Voice: speak or not, the language, the voice (built each time, so newly added voices show up).
    void BuildVoiceMenu(WF.ToolStripMenuItem voice)
    {
        voice.DropDownItems.Clear();
        var speak = new WF.ToolStripMenuItem("Speak", null, (_, _) => { Voice.Enabled = !Voice.Enabled; if (Voice.Enabled) Voice.Test(); }) { Checked = Voice.Enabled };
        voice.DropDownItems.Add(speak);
        voice.DropDownItems.Add(new WF.ToolStripSeparator());
        foreach (var (title, code) in new[] { ("Español", "es"), ("English", "en") })
            voice.DropDownItems.Add(new WF.ToolStripMenuItem(title, null, (_, _) => { Voice.Language = code; Voice.Choice = ""; Voice.Test(); })
                                    { Checked = Voice.Language == code });
        voice.DropDownItems.Add(new WF.ToolStripSeparator());
        var voices = Voice.Voices();
        voice.DropDownItems.Add(new WF.ToolStripMenuItem($"Best available ({voices.FirstOrDefault() ?? "none"})", null, (_, _) => { Voice.Choice = ""; Voice.Test(); })
                                { Checked = Voice.Choice == "" });
        foreach (var name in voices.Take(14))
            voice.DropDownItems.Add(new WF.ToolStripMenuItem(name, null, (_, _) => { Voice.Choice = name; Voice.Test(); }) { Checked = Voice.Choice == name });
        voice.DropDownItems.Add(new WF.ToolStripSeparator());
        voice.DropDownItems.Add("Test the Voice", null, (_, _) => Voice.Test());
        voice.DropDownItems.Add("Get More Voices… (Windows Settings)", null, (_, _) => Voice.OpenVoiceSettings());
    }

    static WF.ToolStripMenuItem Toggle(WF.ContextMenuStrip menu, string title, Func<bool> get, Action<bool> set)
    {
        var item = new WF.ToolStripMenuItem(title) { Checked = get() };
        item.Click += (_, _) => { set(!get()); item.Checked = get(); };
        menu.Items.Add(item);
        return item;
    }

    static Icon TrayIcon()
    {
        using var stream = Sprites.Resource("sprites/tray.png");
        using var source = new Bitmap(stream);
        using var small = new Bitmap(source, new System.Drawing.Size(32, 32));
        return Icon.FromHandle(small.GetHicon());
    }

    void ToggleHidden()
    {
        hiddenByUser = !hiddenByUser;
        if (hiddenByUser) pill.Hide();
        else if (!asleep) pill.Show();
    }

    void SetDock(string d)
    {
        Settings.SetString("Dock", d);
        pill.SetDock(d);
    }

    void StartPreview(string key)
    {
        var (mood, activity, celebration) = key switch
        {
            "waiting" => (Mood.Waiting, "command", "normal"),
            "done" => (Mood.Done, "command", "normal"),
            "done-push" => (Mood.Done, "command", "push"),
            "done-tests" => (Mood.Done, "command", "tests"),
            "oops" => (Mood.Working, "oops", "normal"),
            "coffee" => (Mood.Working, "coffee", "normal"),
            "working" => (Mood.Working, "command", "normal"),
            _ => (Mood.Working, key, "normal"),
        };
        double secs = mood == Mood.Done ? 12 : 10;
        if (hiddenByUser) ToggleHidden();
        model.StartPreview(mood, activity, celebration, secs);
        pill.Peek(secs);
    }

    void ToggleConnect()
    {
        try
        {
            if (Setup.Connected)
            {
                Setup.DisconnectHooks();
                Settings.Set("Connected", false);
                Note("Disconnected", "Claude Code won't report to Claude Viernes any more.");
            }
            else
            {
                var note = Setup.ConnectHooks();
                Settings.Set("Connected", true);
                Note("Connected to Claude Code", note ?? "New Claude Code sessions will show up here.");
            }
        }
        catch (Exception e)
        {
            MessageBox.Show("Couldn't update Claude Code's settings.json:\n\n" + e.Message, "Claude Viernes");
        }
    }

    void Uninstall()
    {
        var answer = MessageBox.Show(
            "Uninstall Claude Viernes?\n\nThis removes its Claude Code hooks (your other settings stay), the login item, and the app.",
            "Claude Viernes", MessageBoxButton.YesNo, MessageBoxImage.Question);
        if (answer != MessageBoxResult.Yes) return;
        Setup.Uninstall();
        Quit();
    }

    void Quit()
    {
        tray.Visible = false;
        Application.Current.Shutdown();
    }
}
