import Cocoa
import QuartzCore
import Carbon.HIToolbox

// MARK: - Private Touch Bar API (the same calls Pock / MTMR use to own the Touch Bar globally)

enum PrivateTouchBar {
    private static let dfr = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_NOW)

    static func setControlStripPresence(_ id: NSTouchBarItem.Identifier, _ on: Bool) {
        guard let sym = dlsym(dfr, "DFRElementSetControlStripPresenceForIdentifier") else { return }
        typealias F = @convention(c) (CFString, Bool) -> Void
        unsafeBitCast(sym, to: F.self)(id.rawValue as CFString, on)
    }

    static func showCloseBox(_ on: Bool) {
        guard let sym = dlsym(dfr, "DFRSystemModalShowsCloseBoxWhenFrontMost") else { return }
        typealias F = @convention(c) (Bool) -> Void
        unsafeBitCast(sym, to: F.self)(on)
    }

    static func addSystemTrayItem(_ item: NSTouchBarItem) {
        let sel = NSSelectorFromString("addSystemTrayItem:")
        guard let m = class_getClassMethod(NSTouchBarItem.self, sel) else { return }
        typealias F = @convention(c) (AnyClass, Selector, NSTouchBarItem) -> Void
        unsafeBitCast(method_getImplementation(m), to: F.self)(NSTouchBarItem.self, sel, item)
    }

    static func present(_ bar: NSTouchBar, trayId: NSTouchBarItem.Identifier) {
        let sel = NSSelectorFromString("presentSystemModalTouchBar:systemTrayItemIdentifier:")
        guard let m = class_getClassMethod(NSTouchBar.self, sel) else { return }
        typealias F = @convention(c) (AnyClass, Selector, NSTouchBar, NSString) -> Void
        unsafeBitCast(method_getImplementation(m), to: F.self)(NSTouchBar.self, sel, bar, trayId.rawValue as NSString)
    }

    static func minimize(_ bar: NSTouchBar) {
        let sel = NSSelectorFromString("minimizeSystemModalTouchBar:")
        guard let m = class_getClassMethod(NSTouchBar.self, sel) else { return }
        typealias F = @convention(c) (AnyClass, Selector, NSTouchBar) -> Void
        unsafeBitCast(method_getImplementation(m), to: F.self)(NSTouchBar.self, sel, bar)
    }
}

// MARK: - Status model (reads the files the Claude Code hook writes)

final class StatusModel {
    struct Session {
        var id: String; var state: String; var since: Double; var workStart: Double; var updated: Double; var tool: String
        var detail = ""   // what the tool works on: a file's name, or what a command does
    }

    static let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/claudebar/sessions")
    static let doneHold: Double = 60         // wave the flag this long, then go back to idle
    static let staleWorking: Double = 20 * 60

    private(set) var mood: Mood = .idle
    private(set) var animStart = CACurrentMediaTime()
    private(set) var sessions: [Session] = []
    private var lastPoll = 0.0
    private var preview: (mood: Mood, until: Double)?
    /// What a menu preview shows on top of the mood (activity, celebration, night...).
    struct PreviewExtras { var activity: Activity? = nil; var celebration: Celebration = .normal; var oops = false
        var night = false; var heavy = false; var workSecs: Double = 30 }
    private var previewExtras = PreviewExtras()
    var onMoodChange: ((Mood) -> Void)?

    func tick() {
        let now = CACurrentMediaTime()
        guard now - lastPoll >= 0.4 else { return }
        lastPoll = now
        sessions = Self.readSessions()
        // A swipe's view ran out: back to all sessions, quietly (no sounds or pop-ups).
        if viewing != nil, viewed == nil {
            viewing = nil
            sceneCache = nil
            let back = computeMood()
            if back != mood, preview == nil { mood = back; animStart = now }
        }
        var m = computeMood()
        if let p = preview {
            if now < p.until { m = p.mood } else { preview = nil }
        }
        setMood(m)
    }

    func startPreview(_ m: Mood, extras: PreviewExtras = PreviewExtras()) {
        previewExtras = extras
        sceneCache = nil
        preview = (m, CACurrentMediaTime() + (m == .done ? 20 : (extras.workSecs > 600 ? 26 : 12)))
        mood = m == .idle ? .working : .idle   // force a change so the animation restarts
        lastPoll = 0
        tick()
    }

    private func setMood(_ m: Mood) {
        guard m != mood else { return }
        mood = m
        animStart = CACurrentMediaTime()
        sceneCache = nil
        onMoodChange?(m)
    }

    private static func readSessions() -> [Session] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: dir.path) else { return [] }
        let now = Date().timeIntervalSince1970
        var out: [Session] = []
        for f in files where !f.hasPrefix(".") {
            let url = dir.appendingPathComponent(f)
            guard let s = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let parts = s.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", maxSplits: 5).map(String.init)
            guard parts.count >= 4, let since = Double(parts[1]), let ws = Double(parts[2]), let up = Double(parts[3]) else { continue }
            if now - up > 12 * 3600 { try? fm.removeItem(at: url); continue }   // abandoned session
            out.append(Session(id: f, state: parts[0], since: since, workStart: ws, updated: up,
                               tool: parts.count > 4 ? parts[4] : "", detail: parts.count > 5 ? parts[5] : ""))
        }
        return out
    }

    var working: [Session] {
        let now = Date().timeIntervalSince1970
        return sessions.filter { $0.state == "working" && now - $0.updated < Self.staleWorking }
    }
    var waiting: [Session] { sessions.filter { $0.state == "waiting" } }
    var done: [Session] {
        let now = Date().timeIntervalSince1970
        return sessions.filter { $0.state == "done" && now - $0.since < Self.doneHold }
    }

    // MARK: Viewing one session (swipe on the mascot)

    /// Swiped to one session: the bar shows it alone for a while. Until then, nil: all of them.
    private(set) var viewing: (id: String, until: Double)?

    /// The session swiped to, while that lasts and it's still open. Another session asking for
    /// permission ends it: that always shows.
    var viewed: Session? {
        guard let v = viewing, CACurrentMediaTime() < v.until, let s = sessions.first(where: { $0.id == v.id }) else { return nil }
        if !waiting.isEmpty, !waiting.contains(where: { $0.id == s.id }) { return nil }
        return s
    }

    /// Shows the next (+1) or previous (-1) session, in the sessions page's order.
    func view(step: Int) {
        let order = sessionChips().map(\.id)
        guard !order.isEmpty else { return }
        let current = viewed?.id ?? focusSession?.id
        let i = current.flatMap { order.firstIndex(of: $0) } ?? (step > 0 ? -1 : 0)
        let next = order[((i + step) % order.count + order.count) % order.count]
        viewing = (next, CACurrentMediaTime() + 20)
        sceneCache = nil
        let m = computeMood()
        if m != mood { mood = m; animStart = CACurrentMediaTime() }   // quietly: no sounds or pop-ups for a swipe
    }

    /// Keeps the session on screen a while longer (you're using the bar).
    func keepViewing() { if let v = viewing { viewing = (v.id, CACurrentMediaTime() + 20) } }

    // The sessions the bar talks about: all of them, or just the one swiped to.
    var shownWorking: [Session] { viewed.map { v in working.filter { $0.id == v.id } } ?? working }
    var shownWaiting: [Session] { viewed.map { v in waiting.filter { $0.id == v.id } } ?? waiting }
    var shownDone: [Session] { viewed.map { v in done.filter { $0.id == v.id } } ?? done }
    var shownAll: [Session] { viewed.map { [$0] } ?? sessions }

    private func computeMood() -> Mood {
        if !shownWaiting.isEmpty { return .waiting }
        if !shownWorking.isEmpty { return .working }
        if !shownDone.isEmpty { return .done }
        return .idle
    }

    // MARK: Details (shown when you tap the mascot)

    private let reader = TranscriptReader()
    private var detailCache: (at: Double, sid: String?, details: SessionDetails?, limits: Limits?)?

    /// The session the bar is currently about: the one driving the mood, else the most recent.
    var focusSession: Session? {
        let group: [Session]
        switch mood {
        case .waiting: group = shownWaiting
        case .working: group = shownWorking
        case .done: group = shownDone
        case .idle: group = shownAll
        }
        return (group.isEmpty ? shownAll : group).max { $0.updated < $1.updated }
    }

    func detailInfo() -> (SessionDetails?, Limits?) {
        let now = CACurrentMediaTime()
        let sid = focusSession?.id
        if let c = detailCache, now - c.at < 1, c.sid == sid { return (c.details, c.limits) }
        var d: SessionDetails?
        if let sid {
            let meta = Self.dir.deletingLastPathComponent().appendingPathComponent("meta/\(sid)")
            if let lines = (try? String(contentsOf: meta, encoding: .utf8))?.components(separatedBy: "\n"), lines.count > 1 {
                var info = reader.details(transcript: lines[0]) ?? SessionDetails()
                // Lines 5-6 come from the hook; a session last seen by an older hook only has its folder.
                info.project = lines.count > 5 ? lines[4] : (lines[1] as NSString).lastPathComponent
                info.branch = lines.count > 5 ? lines[5] : ""
                d = info
            }
        }
        var l: Limits?
        if let sid, let d { l = Limits.read(sessionId: sid, details: d) }
        detailCache = (now, sid, d, l)
        return (d, l)
    }

    // MARK: Jump to the session (tap)

    /// Brings the app running the focus session to the front (Terminal, iTerm, VS Code, Claude...).
    func activateFocusApp() {
        if let sid = focusSession?.id { activate(sessionId: sid); return }
        focusApp()?.activate(options: [.activateIgnoringOtherApps, .activateAllWindows])
    }

    /// Jumps to one session: its own chat in the Claude app, else the app hosting it (Terminal, VS Code...).
    func activate(sessionId sid: String) {
        if let chat = DesktopApp.chat(forCli: sid) { DesktopApp.open(chat); return }
        (Self.hostApp(meta(sid)) ?? focusApp())?.activate(options: [.activateIgnoringOtherApps, .activateAllWindows])
    }

    /// Context used by one session, in percent of its window.
    func contextPct(sessionId sid: String) -> Double? {
        let lines = meta(sid)
        guard let path = lines.first, !path.isEmpty, let d = reader.details(transcript: path), d.contextTokens > 0 else { return nil }
        let limit = Limits.read(sessionId: sid, details: d)?.contextLimit
            ?? DesktopApp.defaultContextLimit(model: d.model, tokens: d.contextTokens)
        return 100 * Double(d.contextTokens) / Double(limit)
    }

    /// Closes a session: Claude Code gets SIGTERM (the polite "please quit", as closing its window
    /// would), and its files here go. The conversation stays in its transcript (/resume).
    /// false when its Claude Code process can't be found (already gone, or an old hook's session).
    @discardableResult
    func close(sessionId sid: String) -> Bool {
        let lines = meta(sid)
        let pids = (lines.count > 3 ? lines[3] : "").split(separator: " ").compactMap { pid_t($0) }
        let claude = pids.first { kill($0, 0) == 0 && ClaudePresence.isClaudeProcess($0) }
        if let claude { kill(claude, SIGTERM) }
        let base = Self.dir.deletingLastPathComponent()
        for f in ["sessions/\(sid)", "meta/\(sid)", "events/\(sid)"] {
            try? FileManager.default.removeItem(at: base.appendingPathComponent(f))
        }
        sessions.removeAll { $0.id == sid }
        lastPoll = 0
        return claude != nil
    }

    /// The hook's notes on a session: transcript, cwd, app, ancestor pids, project, branch, project commands.
    func meta(_ sid: String) -> [String] {
        let url = Self.dir.deletingLastPathComponent().appendingPathComponent("meta/\(sid)")
        return (try? String(contentsOf: url, encoding: .utf8))?.components(separatedBy: "\n") ?? []
    }

    /// The GUI app hosting a session: walk up from its first ancestor still alive, else its bundle id.
    private static func hostApp(_ lines: [String]) -> NSRunningApplication? {
        let pids = (lines.count > 3 ? lines[3] : "").split(separator: " ").compactMap { pid_t($0) }
        if let live = pids.first(where: { kill($0, 0) == 0 }), let app = guiApp(above: live) { return app }
        if lines.count > 2, !lines[2].isEmpty {
            return NSRunningApplication.runningApplications(withBundleIdentifier: lines[2]).first
        }
        return nil
    }

    func focusApp() -> NSRunningApplication? {
        if let sid = focusSession?.id, let app = Self.hostApp(meta(sid)) { return app }
        // No session info: fall back to the Claude desktop app if it's open.
        return NSRunningApplication.runningApplications(withBundleIdentifier: CommandCatalog.desktopBundleId).first
    }

    /// Where a slash command should go: the app you're in, if it runs a Claude session (its most
    /// recent one), else the app of the session the bar is about.
    func commandTarget() -> (app: NSRunningApplication?, meta: [String]) {
        if let front = NSWorkspace.shared.frontmostApplication {
            for s in sessions.sorted(by: { $0.updated > $1.updated }) {
                let lines = meta(s.id)
                if Self.hostApp(lines)?.processIdentifier == front.processIdentifier { return (front, lines) }
            }
        }
        return (focusApp(), focusSession.map { meta($0.id) } ?? [])
    }

    private var usageCache: (at: Double, usage: AccountUsage?)?
    /// Plan usage from the newest status line snapshot of any session (account-wide).
    func accountUsage() -> AccountUsage? {
        let now = CACurrentMediaTime()
        if let c = usageCache, now - c.at < 2 { return c.usage }
        let u = AccountUsage.latest()
        usageCache = (now, u)
        return u
    }

    private static func guiApp(above pid: pid_t) -> NSRunningApplication? {
        var p = pid
        for _ in 0..<20 where p > 1 {
            if let app = NSRunningApplication(processIdentifier: p), app.activationPolicy == .regular { return app }
            p = parentPid(p)
        }
        return nil
    }

    private static func parentPid(_ pid: pid_t) -> pid_t {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return 0 }
        return info.kp_eproc.e_ppid
    }

    // MARK: Text for the bar

    /// While you dictate (or talk to the assistant): what it heard so far. Set by the speech listener.
    var listening: (text: String, wake: Bool)? { didSet { sceneCache = nil } }
    var assistantName: String { UserDefaults.standard.string(forKey: "assistant.name") ?? "Viernes" }

    /// Several views draw the same scene each frame: work it out once per frame.
    private var sceneCache: (at: Double, scene: Scene)?

    func scene() -> Scene {
        let now = CACurrentMediaTime()
        if let c = sceneCache, now - c.at < 0.01 { return c.scene }
        var sc = makeScene()
        // Swiped to one session: say which.
        if preview == nil, let v = viewed {
            let n = sessions.count
            sc.subtitle = "\(project(v.id))\(n > 1 ? " (\((sessionChips().firstIndex { $0.id == v.id } ?? 0) + 1)/\(n))" : "") · " + sc.subtitle
        }
        // Dictating: what you've said so far.
        if let d = listening {
            sc.title = d.wake ? assistantName : "Listening"
            sc.subtitle = d.text.isEmpty ? (d.wake ? "Listening…" : "Speak, then let go") : "“\(d.text)”"
        }
        sceneCache = (now, sc)
        return sc
    }

    private func makeScene() -> Scene {
        let t = CACurrentMediaTime() - animStart
        let now = Date().timeIntervalSince1970
        let isPreview = preview != nil
        let x = previewExtras
        var heavy = isPreview ? x.heavy : false
        if !isPreview, let pct = focusContextPct() { heavy = pct >= 80 }
        switch mood {
        case .idle:
            let night = isPreview ? x.night : Self.isNight()
            var sub = night ? "Waiting for your prompt · zzz" : "Waiting for your prompt"
            if !isPreview, let alert = usageAlert() { sub += " · " + alert }
            var sc = Scene(mood: .idle, t: t, title: night ? "Sleeping" : "Ready", subtitle: sub)
            sc.night = night; sc.heavy = heavy
            return sc
        case .waiting:
            let n = shownWaiting.count
            var sub = n > 1 ? "\(n) sessions are asking for permission" : "Claude is asking for permission"
            // What it asks for, so you know what ✓ Yes would allow.
            let what = isPreview ? "$ npm test" : shownWaiting.max(by: { $0.updated < $1.updated })
                .flatMap { $0.tool.isEmpty ? nil : Self.permissionLabel(tool: $0.tool, detail: $0.detail) }
            if let what { sub = n > 1 ? "\(n) asking · Allow? \(what)" : "Allow? \(what)" }
            var sc = Scene(mood: .waiting, t: t, title: "Needs you", subtitle: sub)
            sc.heavy = heavy
            return sc
        case .working:
            let dots = String(repeating: ".", count: Int(t * 2.5) % 4)
            let w = shownWorking.sorted { $0.updated > $1.updated }
            var sub: String
            var activity = Activity.build, workSecs = 0.0
            if let s = w.first, !isPreview {
                activity = Activity.from(tool: s.tool)
                workSecs = now - s.workStart
                // With a file or command the label can run long: the time first, so it's never cut off.
                sub = s.detail.isEmpty ? "\(Self.label(for: s.tool)) · \(Self.duration(workSecs))"
                    : "\(Self.duration(workSecs)) · \(Self.label(for: s.tool, detail: s.detail))"
                if w.count > 1 { sub += " · \(w.count) sessions" }
            // Every other 6 s: Claude's own latest words this turn ("I'll check the tests first…").
            if Int(t / 6) % 2 == 1, let d = detailInfo().0, let at = d.lastTextAt,
               at.timeIntervalSince1970 >= s.workStart - 1, !d.lastText.isEmpty {
                sub = "\(Self.duration(workSecs)) · “\(Self.oneLine(d.lastText))”"
            }
            } else {
                activity = x.activity ?? .build
                workSecs = x.workSecs + t
                sub = "\(Self.label(for: Self.sampleTool(activity))) · \(Self.duration(t))"
            }
            if heavy { sub = "Context nearly full · " + sub }
            // A new spinner verb every few seconds, starting somewhere different each prompt.
            let seed = Int(shownWorking.first?.workStart ?? 0) % SpinnerVerbs.all.count
            let verb = SpinnerVerbs.all[(seed + Int(t / 3.2) * 11) % SpinnerVerbs.all.count]  // 11 is coprime with the count, so every verb comes up
            var sc = Scene(mood: .working, t: t, title: verb + dots, subtitle: sub)
            sc.activity = activity; sc.workSecs = workSecs; sc.heavy = heavy
            if isPreview { if x.oops { sc.oops = fmod(t, 4) } }
            else if let s = w.first { sc.oops = fright(sessionId: s.id) }
            return sc
        case .done:
            var sub = "All finished"
            var cel = isPreview ? x.celebration : .normal
            if let s = shownDone.max(by: { $0.since < $1.since }), !isPreview, s.workStart > 0, s.since > s.workStart {
                sub = "Finished in \(Self.duration(s.since - s.workStart))"
                cel = celebration(sessionId: s.id, since: s.workStart)
                if let ch = detailInfo().0?.changes(since: Date(timeIntervalSince1970: s.workStart - 1)) {
                    sub += " · " + Self.changesText(ch)
                }
            } else if isPreview {
                sub += " · " + Self.changesText((3, 120, 45))
            }
            switch cel {
            case .push: sub = "Pushed · " + sub
            case .commit: sub = "Committed · " + sub
            case .tests: sub = "Tests passed · " + sub
            case .normal: break
            }
            var sc = Scene(mood: .done, t: t, title: "Done!", subtitle: sub)
            sc.celebration = cel
            return sc
        }
    }

    /// A message as one short line: no markdown marks, no line breaks.
    static func oneLine(_ text: String, max: Int = 160) -> String {
        let flat = text.replacingOccurrences(of: "[#*`>_]+", with: "", options: .regularExpression)
            .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return flat.count > max ? String(flat.prefix(max)) + "…" : flat
    }

    /// What a permission request would allow: "$ rm -rf build", "Edit main.swift", "Open github.com".
    static func permissionLabel(tool: String, detail: String) -> String {
        let file = (detail as NSString).lastPathComponent
        switch tool {
        case "Bash": return detail.isEmpty ? "Run a command" : detail
        case "Edit", "MultiEdit", "NotebookEdit": return detail.isEmpty ? "Edit a file" : "Edit \(file)"
        case "Write": return detail.isEmpty ? "Write a file" : "Write \(file)"
        case "Read": return detail.isEmpty ? "Read a file" : "Read \(file)"
        case "WebFetch": return "Open " + (URL(string: detail)?.host ?? "a web page")
        case "WebSearch": return detail.isEmpty ? "Search the web" : "Search the web: \(detail)"
        case "Grep", "Glob": return detail.isEmpty ? "Search files" : "Search for \(detail)"
        default:
            if tool.hasPrefix("mcp__") {   // mcp__server__tool
                let parts = tool.dropFirst(5).components(separatedBy: "__")
                return parts.count >= 2 ? "\(parts[0]): \(parts.dropFirst().joined(separator: " "))" : tool
            }
            return "Use \(tool)"
        }
    }

    /// "5h 92% ↻38m" once the 5-hour limit is 90% used, else nil.
    func usageAlert() -> String? {
        guard let u = accountUsage(), let pct = u.fiveHour, pct >= 90 else { return nil }
        let reset = u.fiveReset.map { " ↻" + DetailsRenderer.resetIn($0) } ?? ""
        return "5h \(Int(pct.rounded()))%\(reset)"
    }

    func session(_ sid: String) -> Session? { sessions.first { $0.id == sid } }

    /// The session's project (its folder, or the repository's name).
    func project(_ sid: String) -> String {
        let lines = meta(sid)
        if lines.count > 4, !lines[4].isEmpty { return lines[4] }
        return lines.count > 1 ? (lines[1] as NSString).lastPathComponent : ""
    }

    func details(transcript path: String) -> SessionDetails? { path.isEmpty ? nil : reader.details(transcript: path) }

    /// One session's details from its transcript (not only the one the bar is about).
    func details(sessionId sid: String) -> SessionDetails? {
        guard let path = meta(sid).first, !path.isEmpty else { return nil }
        return reader.details(transcript: path)
    }

    /// "Finished in 3m · 2 files +6 −5" for a session that's done.
    func turnSummary(_ s: Session) -> String {
        var sub = s.workStart > 0 && s.since > s.workStart ? "Finished in \(Self.duration(s.since - s.workStart))" : "All finished"
        if s.workStart > 0, let ch = details(sessionId: s.id)?.changes(since: Date(timeIntervalSince1970: s.workStart - 1)) {
            sub += " · " + Self.changesText(ch)
        }
        return sub
    }

    /// The files the finished turn changed (for its diff), and the app hosting the session.
    func turnFiles() -> (files: [String], host: String?)? {
        guard preview == nil, mood == .done, let s = shownDone.max(by: { $0.since < $1.since }), s.workStart > 0,
              let edits = detailInfo().0?.edits.filter({ $0.at >= Date(timeIntervalSince1970: s.workStart - 1) }), !edits.isEmpty
        else { return nil }
        return (edits.map(\.path), hostBundleId(s.id))
    }

    /// The session's permission mode as the hook last saw it (default, acceptEdits, plan...).
    static func mode(_ meta: [String]) -> String { meta.count > 8 ? meta[8] : "" }

    private var frights: [String: (stamp: Double, start: Double)] = [:]
    private var frightCheck: [String: Double] = [:]
    /// Seconds since a tool failed in this session (the hook logs it), while the fright lasts.
    func fright(sessionId sid: String) -> Double? {
        let now = CACurrentMediaTime()
        if now - (frightCheck[sid] ?? 0) >= 0.5 {
            frightCheck[sid] = now
            let url = Self.dir.deletingLastPathComponent().appendingPathComponent("events/\(sid)")
            let last = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").reversed()
                .first { $0.hasPrefix("fail ") }.flatMap { Double($0.dropFirst(5)) }
            // Timed from when we first see it: the log only has whole seconds.
            if let last, last != frights[sid]?.stamp, Date().timeIntervalSince1970 - last < 5 {
                frights[sid] = (last, now)
            }
        }
        guard let f = frights[sid], now - f.start < Renderer.oopsDuration else { return nil }
        return now - f.start
    }

    /// "3 files +120 −45"
    static func changesText(_ c: (files: Int, added: Int, removed: Int)) -> String {
        "\(c.files) file\(c.files == 1 ? "" : "s") +\(c.added) −\(c.removed)"
    }

    /// The file the status page names, to open in your editor: the one being edited or read now,
    /// or once Claude is done, the last one it changed in that turn. With the app hosting the session.
    func fileToOpen() -> (path: String, host: String?)? {
        guard preview == nil else { return nil }
        switch mood {
        case .working:
            guard let s = shownWorking.max(by: { $0.updated < $1.updated }),
                  ["Edit", "MultiEdit", "Write", "NotebookEdit", "Read"].contains(s.tool), s.detail.hasPrefix("/") else { return nil }
            return (s.detail, hostBundleId(s.id))
        case .done:
            guard let s = shownDone.max(by: { $0.since < $1.since }), s.workStart > 0,
                  let e = detailInfo().0?.edits.last(where: { $0.at >= Date(timeIntervalSince1970: s.workStart - 1) }) else { return nil }
            return (e.path, hostBundleId(s.id))
        default:
            return nil
        }
    }

    private func hostBundleId(_ sid: String) -> String? {
        let lines = meta(sid)
        return lines.count > 2 && !lines[2].isEmpty ? lines[2] : nil
    }

    static func sampleTool(_ a: Activity) -> String {
        switch a {
        case .build: return "mcp__x"; case .read: return "Read"; case .write: return "Edit"
        case .command: return "Bash"; case .web: return "WebFetch"; case .search: return "Grep"
        case .agent: return "Agent"; case .think: return ""
        }
    }

    /// 11 pm to 6 am (switch off with `defaults write com.touchbarclaude.app nightMode -bool NO`).
    static func isNight() -> Bool {
        guard UserDefaults.standard.object(forKey: "nightMode") as? Bool ?? true else { return false }
        let h = Calendar.current.component(.hour, from: Date())
        return h >= 23 || h < 6
    }

    /// Context of the session the bar is about, in percent.
    func focusContextPct() -> Double? {
        let (d, l) = detailInfo()
        guard let d, d.contextTokens > 0, let lim = l?.contextLimit, lim > 0 else { return nil }
        return 100 * Double(d.contextTokens) / Double(lim)
    }

    /// The session asking for permission (the newest one, if several).
    var waitingSessionId: String? { shownWaiting.max { $0.updated < $1.updated }?.id }

    /// A few characters for small spaces (the island's right side): time at work, "!" or "✓".
    func shortStatus() -> (String, NSColor) {
        switch mood {
        case .idle:
            // The 5-hour limit nearly used up: its percentage, in amber.
            if let pct = accountUsage()?.fiveHour, pct >= 90 { return ("\(Int(pct.rounded()))%", NSColor(srgbRed: 1, green: 0.62, blue: 0.2, alpha: 1)) }
            return ("", .clear)
        case .waiting: return ("!", NSColor(srgbRed: 1, green: 0.62, blue: 0.2, alpha: 1))
        case .done: return ("✓", NSColor(srgbRed: 0.45, green: 0.85, blue: 0.5, alpha: 1))
        case .working:
            let secs: Double
            if preview == nil, let s = shownWorking.max(by: { $0.updated < $1.updated }) {
                secs = Date().timeIntervalSince1970 - s.workStart
            } else {
                secs = CACurrentMediaTime() - animStart
            }
            let s = Int(max(0, secs))
            return (s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m" : "\(s / 3600)h", NSColor(white: 1, alpha: 0.8))
        }
    }

    /// The app that hosts a session (the Claude app for its chats).
    func hostApp(sessionId sid: String) -> NSRunningApplication? {
        if DesktopApp.chat(forCli: sid) != nil {
            return NSRunningApplication.runningApplications(withBundleIdentifier: CommandCatalog.desktopBundleId).first
        }
        return Self.hostApp(meta(sid)) ?? focusApp()
    }

    private var celebrationCache: [String: (at: Double, kind: Celebration)] = [:]
    /// What a finished turn achieved, from the events the hook logged (git push, commit, passing tests).
    func celebration(sessionId sid: String, since: Double) -> Celebration {
        let now = CACurrentMediaTime()
        if let c = celebrationCache[sid], now - c.at < 2 { return c.kind }
        let url = Self.dir.deletingLastPathComponent().appendingPathComponent("events/\(sid)")
        var best = Celebration.normal
        let rank: [Celebration: Int] = [.normal: 0, .tests: 1, .commit: 2, .push: 3]
        for line in ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n") {
            let parts = line.split(separator: " ")
            guard parts.count >= 2, let ts = Double(parts[1]), ts >= since - 1 else { continue }
            let k: Celebration = parts[0] == "push" ? .push : parts[0] == "commit" ? .commit : parts[0] == "tests" ? .tests : .normal
            if rank[k]! > rank[best]! { best = k }
        }
        celebrationCache[sid] = (now, best)
        return best
    }

    /// With what the tool works on, when the hook said: "Editing main.swift", "Run the tests".
    static func label(for tool: String, detail: String) -> String {
        guard !detail.isEmpty else { return label(for: tool) }
        let file = (detail as NSString).lastPathComponent   // the hook passes files' full paths
        switch tool {
        case "Edit", "MultiEdit", "NotebookEdit": return "Editing \(file)"
        case "Write": return "Writing \(file)"
        case "Read": return "Reading \(file)"
        case "Bash": return detail
        case "WebFetch": return URL(string: detail)?.host.map { "Reading \($0)" } ?? label(for: tool)
        case "WebSearch": return "Searching the web: \(detail)"
        case "Grep", "Glob": return "Searching for \(detail)"
        default: return label(for: tool)
        }
    }

    static func label(for tool: String) -> String {
        switch tool {
        case "": return "Thinking"
        case "Bash", "BashOutput", "KillShell": return "Running a command"
        case "Edit", "MultiEdit", "Write", "NotebookEdit": return "Editing files"
        case "Read": return "Reading files"
        case "Grep", "Glob", "LS": return "Searching the code"
        case "WebFetch", "WebSearch": return "Browsing the web"
        case "Task", "Agent": return "Running a subagent"
        case "TodoWrite": return "Planning"
        default: return tool.hasPrefix("mcp__") ? "Using a tool" : tool
        }
    }

    static func duration(_ s: Double) -> String {
        let s = Int(max(0, s))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \(s % 3600 / 60)m"
    }
}

// MARK: - Spinner verbs (the playful words Claude Code shows while it works)

enum SpinnerVerbs {
    // Only words of similar width (about 65-86 pt at the title font), so the subtitle column
    // stays tight: no gap left by one very long word, no tiny ones that look lost.
    static let all = [
        "Forging", "Herding", "Stewing", "Brewing", "Ideating", "Crafting", "Honking",
        "Hustling", "Whirring", "Thinking", "Clauding", "Doodling", "Noodling", "Hatching",
        "Finagling", "Churning", "Shucking", "Puttering", "Tinkering", "Moseying", "Conjuring",
        "Mustering", "Wrangling", "Pondering", "Crunching", "Cogitating", "Marinating", "Simmering",
    ]
}

// MARK: - Views

/// One layer of the full bar, drawn by a closure. Taps go through to the bar underneath.
final class PartView: NSView {
    private let paint: (CGContext, CGRect) -> Void
    init(paint: @escaping (CGContext, CGRect) -> Void) {
        self.paint = paint
        super.init(frame: .zero)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        paint(c, bounds)
    }
}

final class MascotView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }   // clickable in the island
    let model: StatusModel
    let compact: Bool
    var onTap: (() -> Void)?
    /// Tap with its position; return true when handled (then onTap is skipped).
    var onTapAt: ((CGPoint) -> Bool)?
    var onLongPress: (() -> Void)?
    /// The finger lifted after a long press (dictation ends).
    var onHoldEnd: (() -> Void)?
    /// A swipe across: -1 left, +1 right.
    var onSwipe: ((Int) -> Void)?
    private var swallowTap = false
    /// Full bar only: show model / context / usage instead of the status text.
    var detailsUntil: Double = 0
    var showingDetails: Bool { !compact && CACurrentMediaTime() < detailsUntil }
    func toggleDetails() { detailsUntil = showingDetails ? 0 : CACurrentMediaTime() + 15 }
    /// ⏹ tapped once: until then, a second tap stops Claude.
    var stopArmedUntil: Double = 0
    var stopArmed: Bool { CACurrentMediaTime() < stopArmedUntil }

    /// Full bar while Claude works: its task list and ⏹ Stop take the right side.
    var showsWorkControls: Bool { !compact && stage != nil && model.mood == .working && !showingDetails }
    var taskProgress: (done: Int, total: Int, current: String)? {
        showsWorkControls ? model.detailInfo().0?.taskProgress : nil
    }
    /// Ready or done with the context 80%+ full: a /compact button, with how full it is.
    var compactPct: Double? {
        guard !compact, stage != nil, !showingDetails, model.mood == .idle || model.mood == .done,
              let p = model.focusContextPct(), p >= 80 else { return nil }
        return p
    }

    /// Room the right side takes from the status text.
    var rightReserve: CGFloat {
        if model.mood == .waiting { return QuickGauges.width + 8 }
        if compactPct != nil { return CompactButton.width + 10 }
        if showsWorkControls { return WorkControls.width(bounds, tasks: taskProgress != nil) + 10 }
        return 0
    }

    init(model: StatusModel, compact: Bool) {
        self.model = model
        self.compact = compact
        super.init(frame: NSRect(x: 0, y: 0, width: compact ? 46 : MascotView.fullWidth, height: 30))
        wantsLayer = true
        let tap = NSClickGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.allowedTouchTypes = .direct
        addGestureRecognizer(tap)
        let hold = NSPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.allowedTouchTypes = .direct
        hold.minimumPressDuration = 0.45
        addGestureRecognizer(hold)
        if !compact {
            let pan = NSPanGestureRecognizer(target: self, action: #selector(panned(_:)))
            pan.allowedTouchTypes = .direct
            addGestureRecognizer(pan)
        }
        if !compact { setUpParts() }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Room for the page + the page switcher (100 + 8). The 15"/16" Touch Bar has 660 pt for apps; the 13" one
    /// (2008 px, not 2170) about 81 pt less, and the switcher buttons would be dropped if the page didn't shrink.
    /// Override with `defaults write com.touchbarclaude.app pageWidth -float <pt>`.
    static let fullWidth: CGFloat = {
        if let w = UserDefaults.standard.object(forKey: "pageWidth") as? Double, w >= 300 { return CGFloat(w) }
        return smallTouchBar ? 467 : 552
    }()

    /// 13-inch MacBook Pros with a Touch Bar (2016-2022).
    static var smallTouchBar: Bool {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var buf = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &buf, &size, nil, 0)
        let model = String(cString: buf)
        return ["MacBookPro13,2", "MacBookPro13,1", "MacBookPro14,2", "MacBookPro15,2", "MacBookPro15,4",
                "MacBookPro16,2", "MacBookPro16,3", "MacBookPro17,1", "Mac14,7"].contains(model)
    }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: compact ? 46 : Self.fullWidth, height: 30) }

    @objc private func tapped(_ g: NSClickGestureRecognizer) {
        if swallowTap { swallowTap = false; return }   // the finger-up that ended a long press
        if onTapAt?(g.location(in: self)) == true { return }
        onTap?()
    }

    @objc private func held(_ g: NSPressGestureRecognizer) {
        switch g.state {
        case .began:
            swallowTap = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.swallowTap = false }
            onLongPress?()
        case .ended, .cancelled, .failed:
            onHoldEnd?()
        default: break
        }
    }

    @objc private func panned(_ g: NSPanGestureRecognizer) {
        guard g.state == .ended else { return }
        let dx = g.translation(in: self).x
        if abs(dx) > 40 { onSwipe?(dx < 0 ? 1 : -1) }   // swipe left: the next session
    }

    /// Where the subtitle starts (the title's column, as Renderer.drawText lays it out).
    func subtitleMinX() -> CGFloat {
        let sc = model.scene()
        let title = sc.mood == .working ? Renderer.workingTitleWidth
            : NSAttributedString(string: sc.title, attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold)]).size().width
        return Renderer.textX(bounds) + title + 10
    }

    /// A thin line along the bottom that fills with the context used: green, amber, then red.
    private func drawContextStrip(_ c: CGContext, pct: Double, height: CGFloat = 2) {
        let p = min(1, max(0, pct / 100))
        c.setFillColor(CGColor(gray: 1, alpha: 0.10))
        c.fill(CGRect(x: 0, y: bounds.maxY - height, width: bounds.width, height: height))
        let color: CGColor = p < 0.6 ? CGColor(srgbRed: 0.55, green: 0.82, blue: 0.49, alpha: 0.9)
            : p < 0.8 ? CGColor(srgbRed: 0.95, green: 0.76, blue: 0.31, alpha: 0.95)
            : CGColor(srgbRed: 0.91, green: 0.40, blue: 0.36, alpha: 1)
        c.setFillColor(color)
        c.fill(CGRect(x: 0, y: bounds.maxY - height, width: bounds.width * CGFloat(p), height: height))
    }

    /// The Control Strip mascot: how many sessions need you, and the context strip.
    private func drawTrayBadges(_ c: CGContext) {
        if let p = model.focusContextPct() { drawContextStrip(c, pct: p, height: 2) }
        let n = model.waiting.count
        guard n > 0 else { return }
        let r = CGRect(x: bounds.maxX - 14, y: 1, width: 13, height: 13)
        c.setFillColor(CGColor(srgbRed: 1, green: 0.62, blue: 0.2, alpha: 1))
        c.fillEllipse(in: r)
        let s = NSAttributedString(string: "\(min(n, 9))", attributes: [.font: NSFont.systemFont(ofSize: 9, weight: .bold), .foregroundColor: NSColor.black])
        let sz = s.size()
        s.draw(at: NSPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2))
    }

    // The full bar draws the mascot and the status text in two layers of their own: the mascot
    // changes every frame, the text a few times a second at most, and laying out text is most
    // of what a frame would cost. This view itself only draws the waiting pulse and the details.
    private var stage: PartView?
    private var label: PartView?
    private var lastText = ""

    /// Called every frame.
    func advance() {
        guard !compact, let stage, let label else { needsDisplay = true; return }
        let details = showingDetails
        stage.isHidden = details
        label.isHidden = details
        let sc = model.scene()
        let tasks = taskProgress.map { "\($0.done)/\($0.total) \($0.current)" } ?? ""
        let ctx = model.focusContextPct().map { Int($0) } ?? -1
        let key = "\(sc.title)\n\(sc.subtitle)\n\(details)\n\(model.mood)\n\(tasks)\n\(stopArmed)\n\(compactPct.map { Int($0) } ?? -1)\n\(ctx)"
        if key != lastText {
            lastText = key
            needsDisplay = true
            label.needsDisplay = true
        } else if model.mood == .waiting || details || (model.mood == .done && sc.t < Self.doneFlash) {
            needsDisplay = true   // the pulse, the mascot beside the details, or the done flash
        }
        if !details { stage.needsDisplay = true }
    }

    override func layout() {
        super.layout()
        let tx = Renderer.textX(bounds)
        stage?.frame = NSRect(x: 0, y: 0, width: min(bounds.width, tx + 30), height: bounds.height)
        label?.frame = NSRect(x: tx, y: 0, width: max(0, bounds.width - tx), height: bounds.height)
    }

    private func setUpParts() {
        let stage = PartView { [unowned self] c, b in
            Renderer.draw(c, bounds: b, scene: self.model.scene(), compact: false, text: false)
        }
        let label = PartView { [unowned self] _, b in
            let maxX = self.bounds.width - 6 - self.rightReserve
            Renderer.drawText(self.model.scene(), x: 0, maxX: maxX - Renderer.textX(self.bounds), bounds: b)
        }
        addSubview(stage)
        addSubview(label)
        self.stage = stage
        self.label = label
    }

    static let doneFlash = 1.6

    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        // The page takes on the state's colour: a calm blue at work, a green flash when done.
        if !compact, model.mood == .working {
            c.setFillColor(CGColor(srgbRed: 0.42, green: 0.61, blue: 0.80, alpha: 0.09))
            c.fill(bounds)
        } else if !compact, model.mood == .done, model.scene().t < Self.doneFlash {
            let k = 1 - model.scene().t / Self.doneFlash
            c.setFillColor(CGColor(srgbRed: 0.45, green: 0.85, blue: 0.5, alpha: CGFloat(0.28 * k)))
            c.fill(bounds)
        }
        if model.mood == .waiting {
            // Pulse the background orange so it's seen from the corner of the eye.
            let t = model.scene().t
            let k = 0.5 + 0.5 * sin(t * 2 * .pi / 1.2)
            let a = t < 10 ? 0.12 + 0.2 * k : 0.06 + 0.08 * k
            c.setFillColor(CGColor(srgbRed: 1, green: 0.55, blue: 0.15, alpha: CGFloat(a)))
            c.fill(bounds)
        }
        if showingDetails {
            Renderer.draw(c, bounds: NSRect(x: 0, y: 0, width: 46, height: bounds.height), scene: model.scene(), compact: true)
            let (d, l) = model.detailInfo()
            DetailsRenderer.draw(c, bounds: bounds, details: d, limits: l)
        } else if compact {
            Renderer.draw(c, bounds: bounds, scene: model.scene(), compact: true)
            drawTrayBadges(c)
        } else if stage == nil {
            Renderer.draw(c, bounds: bounds, scene: model.scene(), compact: false)
        } else {
            // The mascot and the status are drawn by their own layers (see advance()).
            // While Claude asks for permission, Yes / No take the right side.
            if model.mood == .waiting { QuickGauges.drawAnswerButtons(c, bounds: bounds) }
            // While Claude works: its tasks and ⏹ Stop.
            if showsWorkControls { WorkControls.draw(c, bounds: bounds, progress: taskProgress, armed: stopArmed) }
            if let p = compactPct { CompactButton.draw(c, bounds: bounds, pct: p) }
            if let p = model.focusContextPct() { drawContextStrip(c, pct: p) }
        }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSTouchBarDelegate, NSMenuDelegate {
    let model = StatusModel()
    let trayId = NSTouchBarItem.Identifier("com.touchbarclaude.tray")
    let mainId = NSTouchBarItem.Identifier("com.touchbarclaude.main")
    let navId = NSTouchBarItem.Identifier("com.touchbarclaude.nav")
    let escId = NSTouchBarItem.Identifier("com.touchbarclaude.esc")
    var bar: NSTouchBar!
    var trayView: MascotView!
    var fullView: MascotView!
    var statusItem: NSStatusItem!

    // Pages: the mascot (status), "/" (slash commands) and stats, switched from the right of the bar.
    enum Page: Int { case status, commands, sessions, stats }
    private(set) var page: Page = .status
    let pageHost = NSView()
    let commandsPage = CommandsPage(frame: .zero)
    let sessionsPage = SessionsPage(frame: .zero)
    private var lastSessionsRefresh = 0.0
    let today = TodayStats()
    var statsView: StatsView!
    var nav: NSSegmentedControl!
    static let navWidth: CGFloat = 100

    /// Press Return after typing a command (off: it's typed and you press Return yourself).
    var runCommands: Bool {
        get { UserDefaults.standard.object(forKey: "runCommands") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "runCommands") }
    }
    var timer: Timer?
    let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    /// Bring the bar back on every status change, Ready included. Closing it with ✕ (or Hide)
    /// still works: it stays closed until Claude's status next changes.
    var keepShowing: Bool {
        get { UserDefaults.standard.object(forKey: "keepShowing") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "keepShowing") }
    }
    let keepItem = NSMenuItem(title: "Keep on Touch Bar", action: nil, keyEquivalent: "")
    /// While any screenshot UI is on screen (⌘⇧3 thumbnail, ⌘⇧4 crosshair, ⌘⇧5 toolbar, ⌘⇧6),
    /// the bar steps aside so the Touch Bar shows the screenshot controls (Cancel, Options...).
    private var steppedAside = false
    private var lastScreenshotCheck = 0.0
    private static let screenshotApps: Set<String> = ["com.apple.screencaptureui", "com.apple.screencapture", "com.apple.Screenshot"]

    private static var screenshotPidCache: [pid_t: Bool] = [:]

    /// The processes that put screenshot UI on screen (short names, as the kernel lists them).
    private static let screenshotProcesses: Set<String> = ["screencaptureui", "screencapture", "Screenshot"]

    /// Checks window owners only (no window titles or contents, so no Screen Recording permission).
    private static func screenshotOnScreen() -> Bool {
        // Listing every window makes WindowServer do work, twice a second: skip it unless a screenshot
        // process is running at all (most of the time none is).
        guard ClaudePresence.processRunning(namedAny: screenshotProcesses) else { return false }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        if screenshotPidCache.count > 500 { screenshotPidCache = [:] }
        return list.contains { w in
            let name = (w[kCGWindowOwnerName as String] as? String ?? "").lowercased()
            if name.contains("screencapture") || name == "screenshot" { return true }
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t else { return false }
            // Asking for an app's bundle id is a round trip to Launch Services: once per process is enough.
            if let known = screenshotPidCache[pid] { return known }
            let isShot = screenshotApps.contains(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "")
            screenshotPidCache[pid] = isShot
            return isShot
        }
    }

    private func checkScreenshot() {
        let now = CACurrentMediaTime()
        guard now - lastScreenshotCheck > 0.5 else { return }
        lastScreenshotCheck = now
        let on = Self.screenshotOnScreen()
        if on, !steppedAside {
            steppedAside = true
            PrivateTouchBar.minimize(bar)   // barPresented stays: it comes back when the screenshot is done
        } else if !on, steppedAside {
            steppedAside = false
            if keepShowing { showBar() } else { barPresented = false }   // it stays minimized
        }
    }

    var autoShow: Bool {
        get { UserDefaults.standard.object(forKey: "autoShow") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoShow") }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        let titleFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
        Renderer.workingTitleWidth = SpinnerVerbs.all
            .map { NSAttributedString(string: $0 + "...", attributes: [.font: titleFont]).size().width }
            .max() ?? 82
        fullView = MascotView(model: model, compact: false)
        fullView.widthAnchor.constraint(equalToConstant: MascotView.fullWidth).isActive = true
        trayView = MascotView(model: model, compact: true)
        trayView.widthAnchor.constraint(equalToConstant: 46).isActive = true
        // Tap: jump to the app running Claude. Long-press: model / context / usage details.
        trayView.onTap = { [weak self] in self?.showBar() }
        trayView.onLongPress = { [weak self] in
            self?.showBar()
            self?.setPage(.status)
            self?.fullView.detailsUntil = CACurrentMediaTime() + 15
        }
        fullView.onTap = { [weak self] in self?.model.activateFocusApp() }
        fullView.onTapAt = { [weak self] pt in self?.tappedStatus(at: pt) ?? false }
        // Hold the mascot and talk: what you say goes to Claude. Swipe across: the next session.
        fullView.onLongPress = { [weak self] in self?.startDictation() }
        fullView.onHoldEnd = { [weak self] in self?.listener.endHold() }
        fullView.onSwipe = { [weak self] step in
            self?.model.view(step: step)
            self?.fullView.advance()
        }
        setupPages()

        if useScreenTop {
            // No Touch Bar (or you'd rather see it on screen): the same pages live in the island instead.
            island = Island(model: model, pageHost: pageHost, nav: nav, pageWidth: MascotView.fullWidth, navWidth: Self.navWidth)
        } else {
            bar = NSTouchBar()
            bar.delegate = self
            bar.defaultItemIdentifiers = [mainId, navId]
            // Where the system would put ✕: the focus key (25 minutes with no voice or alerts, then a summary).
            bar.escapeKeyReplacementItemIdentifier = escId

            let tray = NSCustomTouchBarItem(identifier: trayId)
            tray.view = trayView
            PrivateTouchBar.addSystemTrayItem(tray)
            PrivateTouchBar.setControlStripPresence(trayId, true)
            PrivateTouchBar.showCloseBox(false)   // no ✕: hide the bar from the menu bar icon instead
        }

        setupMenuBar()

        model.onMoodChange = { [weak self] m in
            guard let self, !self.steppedAside else { return }
            if self.keepShowing || (self.autoShow && m != .idle) { self.showBar() }
            if m == .waiting { self.setPage(.status) }   // Claude needs you: show that, whatever page is up
            self.island?.moodChanged(m)
            // While a Focus is on, no sounds.
            let quiet = FocusMode.isOn
            if m == .waiting, self.soundWaiting, !quiet { NSSound(named: "Glass")?.play() }
            if m == .done, self.soundDone, !quiet { NSSound(named: "Hero")?.play() }
        }
        model.tick()
        if onlyWithClaude && !ClaudePresence.isRunning() {
            sleep()   // started at login with no Claude around: stay out of sight until one starts
        } else {
            startAnimating()
            showBar()
        }
        watchForClaude()
        updater.onChange = { [weak self] in self?.refreshUpdateUI() }
        updater.start()
        notifier.onAnswer = { [weak self] sid, approve in self?.answer(sessionId: sid, approve: approve) }
        notifier.onOpen = { [weak self] sid in self?.model.activate(sessionId: sid) }
        notifier.start()
        setupHotKeys()
        setupListener()
    }

    // MARK: Only while Claude is running

    /// Show the bar, the Control Strip mascot and the menu bar icon only while the Claude app or
    /// Claude Code in a terminal is running. Otherwise everything is hidden and the animation stops.
    var onlyWithClaude: Bool {
        get { UserDefaults.standard.object(forKey: "onlyWithClaude") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "onlyWithClaude") }
    }
    private(set) var asleep = false
    private var goneSince: Double?
    private var presenceTimer: Timer?

    private func watchForClaude() {
        // The Claude app opening or quitting is announced; Claude Code in a terminal is checked every 2 s.
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if app?.bundleIdentifier == CommandCatalog.desktopBundleId { self?.checkForClaude() }
            }
        }
        let pt = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.checkForClaude() }
        pt.tolerance = 0.5
        RunLoop.main.add(pt, forMode: .common)
        presenceTimer = pt
        watchDisplay()
    }

    private func checkForClaude() {
        if !onlyWithClaude || ClaudePresence.isRunning() {
            goneSince = nil
            if asleep { wake() }
        } else if !asleep {
            // Wait a moment first, so quitting and restarting Claude doesn't make the bar flicker.
            let now = CACurrentMediaTime()
            if let since = goneSince, now - since >= 3 { sleep() } else if goneSince == nil { goneSince = now }
        }
    }

    private func sleep() {
        asleep = true
        goneSince = nil
        if let island {
            island.hide()
        } else {
            minimizeBar()
            PrivateTouchBar.setControlStripPresence(trayId, false)
        }
        statusItem.isVisible = false
        stopAnimating()
        setPage(.status)
        listener.setWake(false)
    }

    private func wake() {
        asleep = false
        if island == nil { PrivateTouchBar.setControlStripPresence(trayId, true) }
        statusItem.isVisible = true
        model.tick()
        startAnimating()
        showBar()
        updateWake()
    }

    private func startAnimating() {
        guard timer == nil, !displayOff else { return }
        timerFPS = wantedFPS()
        let t = Timer(timeInterval: 1.0 / timerFPS, repeats: true) { [weak self] _ in self?.frame() }
        t.tolerance = 0.2 / timerFPS   // lets macOS line our wake-ups up with others
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopAnimating() {
        timer?.invalidate()
        timer = nil
    }

    private var timerFPS = 0.0
    /// Frames per second for what's on screen. Claude at work gets smooth motion; waiting for a
    /// prompt (most of the day) and sleeping need far fewer. Override with
    /// `defaults write com.touchbarclaude.app activeFPS -float 24` (and idleFPS, sleepFPS).
    private func wantedFPS() -> Double {
        func pref(_ k: String, _ d: Double) -> Double {
            let v = UserDefaults.standard.double(forKey: k)
            return v >= 1 && v <= 60 ? v : d
        }
        switch model.mood {
        case .working, .waiting, .done: return pref("activeFPS", 24)
        case .idle: return StatusModel.isNight() ? pref("sleepFPS", 6) : pref("idleFPS", 15)
        }
    }

    // Nothing to draw while the screen is off or locked, or you've switched to another user.
    private var displayOff = false
    private func watchDisplay() {
        let ws = NSWorkspace.shared.notificationCenter
        let off: [Notification.Name] = [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification]
        let on: [Notification.Name] = [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification]
        for n in off { ws.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.setDisplayOff(true) } }
        for n in on { ws.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.setDisplayOff(false) } }
        // A quit app's pid can come back as another process: forget what it was.
        ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { n in
            if let pid = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier {
                Self.screenshotPidCache[pid] = nil
            }
        }
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in self?.setDisplayOff(true) }
        dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in self?.setDisplayOff(false) }
    }

    private func setDisplayOff(_ off: Bool) {
        guard off != displayOff else { return }
        displayOff = off
        if off { stopAnimating() } else if !asleep { model.tick(); startAnimating() }
        updateWake()
    }

    @objc private func toggleOnlyWithClaude(_ sender: NSMenuItem) {
        onlyWithClaude.toggle()
        sender.state = onlyWithClaude ? .on : .off
        checkForClaude()
    }

    private func frame() {
        model.tick()
        trackSessions()
        if wantedFPS() != timerFPS { stopAnimating(); startAnimating() }   // the mood changed: change pace
        if let island { island.tick() } else { checkScreenshot() }
        // Draw the page only while you can see it: the island open, or the bar up on the Touch Bar.
        if pageOnScreen {
            switch page {
            case .status: fullView.advance()
            case .stats:
                today.refresh(ifOlderThan: 15)
                statsView.advance()
            case .sessions:
                let now = CACurrentMediaTime()
                if now - lastSessionsRefresh >= 1 { lastSessionsRefresh = now; sessionsPage.setChips(model.sessionChips()) }
            case .commands: break
            }
        }
        if island == nil { trayView.needsDisplay = true }   // the Control Strip mascot (the island draws its own)
    }

    /// Whether the pages are on screen: the island open, or the bar presented on the Touch Bar.
    private var pageOnScreen: Bool {
        if let island { return island.expanded }
        return barPresented && !steppedAside
    }

    // MARK: Pages

    private func setupPages() {
        statsView = StatsView(model: model, today: today)
        commandsPage.onPick = { [weak self] cmd in self?.send(cmd) }
        sessionsPage.onPick = { [weak self] chip in self?.model.activate(sessionId: chip.id) }
        sessionsPage.onAnswer = { [weak self] sid, approve in self?.answer(sessionId: sid, approve: approve) }
        sessionsPage.onClose = { [weak self] chip in self?.confirmClose(chip) }
        pageHost.translatesAutoresizingMaskIntoConstraints = false
        pageHost.widthAnchor.constraint(equalToConstant: MascotView.fullWidth).isActive = true
        pageHost.heightAnchor.constraint(equalToConstant: 30).isActive = true
        for v in [fullView!, commandsPage, sessionsPage, statsView!] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            pageHost.addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: pageHost.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: pageHost.trailingAnchor),
                v.topAnchor.constraint(equalTo: pageHost.topAnchor),
                v.bottomAnchor.constraint(equalTo: pageHost.bottomAnchor),
            ])
        }

        // Four pages: the mascot (status), "/" (slash commands), sessions and stats.
        nav = FirstClickSegmentedControl(labels: ["", "/", "", ""], trackingMode: .selectOne, target: self, action: #selector(navChanged(_:)))
        nav.setImage(Self.menuIcon(), forSegment: 0)
        for (i, symbol, name) in [(2, "square.stack.fill", "Sessions"), (3, "chart.bar.fill", "Stats")] {
            // Four segments share 92 pt: keep the symbols small enough to sit side by side.
            if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold)) {
                nav.setImage(img, forSegment: i)
            } else {
                nav.setLabel(String(name.prefix(1)), forSegment: i)
            }
        }
        nav.setLabel("/", forSegment: 1)
        nav.font = .systemFont(ofSize: 17, weight: .semibold)
        for i in 0..<4 { nav.setWidth((Self.navWidth - 8) / 4, forSegment: i) }
        nav.widthAnchor.constraint(equalToConstant: Self.navWidth).isActive = true
        setPage(.status)
    }

    func setPage(_ p: Page) {
        page = p
        fullView.isHidden = p != .status
        commandsPage.isHidden = p != .commands
        sessionsPage.isHidden = p != .sessions
        statsView.isHidden = p != .stats
        nav.selectedSegment = p.rawValue
        switch p {
        case .commands: loadCommands()
        case .stats: today.refresh(ifOlderThan: 5); statsView.needsDisplay = true
        case .sessions: sessionsPage.setChips(model.sessionChips()); lastSessionsRefresh = CACurrentMediaTime()
        case .status: break
        }
    }

    @objc private func navChanged(_ sender: NSSegmentedControl) {
        setPage(Page(rawValue: sender.selectedSegment) ?? .status)
    }

    /// The commands for the session you'd be typing into (its app decides which built-ins apply).
    private func loadCommands() {
        let target = model.commandTarget()
        let desktop = target.app?.bundleIdentifier == CommandCatalog.desktopBundleId
            || (target.meta.count > 2 && target.meta[2] == CommandCatalog.desktopBundleId)
            // No terminal in the VS Code / Cursor extension panel or the Claude app: leave out terminal-only commands.
            || (target.meta.count > 7 && ["claude-vscode", "claude-desktop"].contains(target.meta[7]))
        let project = target.meta.count > 6 ? target.meta[6].split(separator: " ").map(String.init) : []
        // The mode button, your recent commands, your quick replies, then every command.
        var list = CommandCatalog.load(desktop: desktop, projectCommands: project)
        let afterRecent = list.firstIndex { !$0.recent } ?? list.count
        list.insert(contentsOf: QuickReplies.load().map { SlashCommand(name: $0, kind: .reply) }, at: afterRecent)
        // Model buttons (the session's model lit up), just before every command.
        let details = model.details(transcript: target.meta.first ?? "")
        let family = details.map { SessionDetails.prettyModel($0.model).lowercased() } ?? ""
        let models = ["opus", "sonnet", "haiku"].map { var c = SlashCommand(name: $0, kind: .model); c.current = family.hasPrefix($0); return c }
        let afterReplies = list.firstIndex { !$0.recent && $0.kind != .reply } ?? list.count
        list.insert(contentsOf: models, at: afterReplies)
        // Copy Claude's last reply / code block, first.
        var copies: [SlashCommand] = []
        if details?.lastText.isEmpty == false { copies.append(SlashCommand(name: "reply", kind: .copy)) }
        if details?.lastCode.isEmpty == false { copies.append(SlashCommand(name: "code", kind: .copy)) }
        list.insert(contentsOf: copies, at: 0)
        if !desktop { list.insert(SlashCommand(name: currentMode(target.meta), kind: .mode), at: 0) }
        commandsPage.setCommands(list)
    }

    /// A tap on the "/" page: a slash command (typed, and run if that's on), a quick reply (sent),
    /// or the mode button (Shift+Tab).
    private func send(_ cmd: SlashCommand) {
        let app = model.commandTarget().app
        switch cmd.kind {
        case .mode: cycleMode(app)
        case .reply: deliver(cmd.name, run: true, to: app)
        case .model: deliver("/model \(cmd.name)", run: true, to: app)
        case .copy:
            let d = model.details(transcript: model.commandTarget().meta.first ?? "")
            let text = cmd.name == "code" ? d?.lastCode ?? "" : d?.lastText ?? ""
            guard !text.isEmpty else { commandsPage.toast("Nothing to copy yet"); return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            commandsPage.toast("Copied \(cmd.name == "code" ? "the code" : "Claude's reply") (\(text.count) characters)")
        default: deliver("/" + cmd.name, run: runCommands, to: app)
        }
    }

    /// Types text into an app running Claude (bringing it forward first), and Return if `run`.
    private func deliver(_ text: String, run: Bool, to app: NSRunningApplication?) {
        guard let app = keyTarget(app) else { return }
        let name = app.localizedName ?? "Claude"
        whenInFront(app) { [weak self] in
            KeyTyper.type(text, pressReturn: run) {
                self?.commandsPage.toast(run ? "Sent \(text) to \(name)" : "Typed \(text) in \(name). Press Return to run it")
            }
        }
    }

    /// The app to send keys to, once typing is allowed; says why not on the "/" page.
    private func keyTarget(_ app: NSRunningApplication?) -> NSRunningApplication? {
        guard KeyTyper.allowed else {
            KeyTyper.requestAccess()
            commandsPage.toast("Allow Claude Viernes in Settings → Privacy & Security → Accessibility, then tap again", seconds: 5)
            return nil
        }
        guard let app else {
            commandsPage.toast("No Claude session found. Start Claude first")
            return nil
        }
        return app
    }

    /// Brings an app forward, then runs `then` once it's really in front, so keystrokes never land
    /// somewhere else.
    private func whenInFront(_ app: NSRunningApplication, then: @escaping () -> Void) {
        let name = app.localizedName ?? "Claude"
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
            app.activate(options: [.activateIgnoringOtherApps, .activateAllWindows])
        }
        func attempt(_ n: Int) {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier {
                DispatchQueue.main.asyncAfter(deadline: .now() + (n == 0 ? 0 : 0.15), execute: then)
            } else if n < 20 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { attempt(n + 1) }
            } else {
                commandsPage.toast("Couldn't bring \(name) to the front. Click it, then tap again")
            }
        }
        attempt(0)
    }

    /// What the mode button shows until the hook reports the real mode: (transcript, mode, when).
    private var predictedMode: (key: String, mode: String, at: Double)?

    /// Shift+Tab in the session: Claude Code goes to its next permission mode (ask, auto-edit, plan).
    private func cycleMode(_ app: NSRunningApplication?) {
        guard let app = keyTarget(app) else { return }
        let meta = model.commandTarget().meta
        let now = currentMode(meta)
        whenInFront(app) { [weak self] in
            KeyTyper.press(48, flags: .maskShift)   // Tab
            guard let self else { return }
            let next = PermissionMode.next(now)
            self.predictedMode = (meta.first ?? "", next, CACurrentMediaTime())
            self.commandsPage.toast("Mode: \(PermissionMode.label(next))")
            self.loadCommands()
        }
    }

    /// The session's permission mode: the hook's, or what a Shift+Tab just switched it to.
    private func currentMode(_ meta: [String]) -> String {
        if let p = predictedMode, p.key == meta.first ?? "", CACurrentMediaTime() - p.at < 120 { return p.mode }
        return StatusModel.mode(meta)
    }

    /// The bar is up on the Touch Bar (not minimized to the Control Strip).
    private var barPresented = false

    @objc func showBar() {
        guard !asleep else { return }
        if let island { island.show() } else { presentBar() }
    }
    @objc func hideBar() {
        if let island { island.hide() } else { minimizeBar() }
    }

    private func presentBar() {
        PrivateTouchBar.present(bar, trayId: trayId)
        let was = barPresented
        barPresented = true
        if !was { fullView.needsDisplay = true; statsView.needsDisplay = true }   // fresh, not the frame it was hidden on
    }

    private func minimizeBar() {
        PrivateTouchBar.minimize(bar)
        barPresented = false
    }

    // MARK: Focus: the key on the left of the Touch Bar
    //
    // A tap starts a focus: for 25 minutes no voice, sounds, notifications or popping up (the bar
    // still shows what's going on). When it ends you hear what happened meanwhile. Tapping it while
    // on asks "End?"; a second tap ends it early.

    /// How long a focus lasts (defaults write com.touchbarclaude.app focus.minutes 50).
    var focusMinutes: Int { let m = UserDefaults.standard.integer(forKey: "focus.minutes"); return m > 0 ? m : 25 }
    private var focusButton: NSButton?
    let focusItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var focusTimer: Timer?
    private var focusArmed = false
    /// The projects where Claude finished during the focus (once per turn).
    private var focusDone = [String]()

    @objc private func focusPressed() {
        guard FocusMode.timerOn else { startFocus(); return }
        if focusArmed { endFocus(); return }
        focusArmed = true
        refreshFocus()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.focusArmed else { return }
            self.focusArmed = false
            self.refreshFocus()
        }
    }

    @objc private func toggleFocus() { FocusMode.timerOn ? endFocus() : startFocus() }

    private func startFocus() {
        FocusMode.until = Date().addingTimeInterval(Double(focusMinutes) * 60)
        focusDone = []
        focusArmed = false
        focusTimer?.invalidate()
        focusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if FocusMode.timerOn { self.refreshFocus() } else { self.endFocus() }
        }
        refreshFocus()
    }

    private func endFocus() {
        focusTimer?.invalidate(); focusTimer = nil
        FocusMode.until = nil
        focusArmed = false
        refreshFocus()
        let es = Voice.language == "es"
        let summary = focusSummary(es: es)
        notifier.note(id: "focus", title: es ? "Fin del foco" : "Focus is over", body: summary)
        Voice.say((es ? "Fin del foco. " : "Focus is over. ") + summary, force: true)
    }

    /// "Claude terminó 2 tareas, en claude-viernes y api. Una sesión te necesita."
    private func focusSummary(es: Bool) -> String {
        var parts = [String]()
        let n = focusDone.count
        if n > 0 {
            let lf = ListFormatter()
            lf.locale = Locale(identifier: es ? "es" : "en")
            let places = lf.string(from: Array(Set(focusDone.filter { !$0.isEmpty })).sorted()) ?? ""
            let where_ = places.isEmpty ? "" : (es ? ", en \(places)" : ", in \(places)")
            parts.append(es ? "Claude terminó \(n == 1 ? "una tarea" : "\(n) tareas")\(where_)."
                            : "Claude finished \(n == 1 ? "a task" : "\(n) tasks")\(where_).")
        }
        let w = model.waiting.count
        if w > 0 {
            parts.append(es ? (w == 1 ? "Una sesión te necesita." : "\(w) sesiones te necesitan.")
                            : (w == 1 ? "A session needs you." : "\(w) sessions need you."))
        }
        if parts.isEmpty { parts.append(es ? "No pasó nada, todo tranquilo." : "Nothing happened meanwhile.") }
        return parts.joined(separator: " ")
    }

    private func refreshFocus() {
        let es = Voice.language == "es"
        if let until = FocusMode.until, FocusMode.timerOn {
            let left = max(0, Int(until.timeIntervalSinceNow.rounded(.up)))
            let clock = String(format: "%d:%02d", left / 60, left % 60)
            focusButton?.title = focusArmed ? (es ? "¿Salir?" : "End?") : clock
            focusButton?.imagePosition = focusArmed ? .noImage : .imageLeading
            focusButton?.bezelColor = .systemIndigo
            focusItem.title = "Focus: \(clock) left (click to end)"
            focusItem.state = .on
        } else {
            focusButton?.title = es ? "Foco" : "Focus"
            focusButton?.imagePosition = .imageLeading
            focusButton?.bezelColor = nil
            focusItem.title = "Focus for \(focusMinutes) min: no voice or alerts"
            focusItem.state = .off
        }
    }

    // MARK: Touch Bar or top of screen

    var island: Island?
    /// Show Claude Viernes at the top of the screen (the island) instead of on the Touch Bar.
    /// Always on for Macs without a Touch Bar.
    var useScreenTop: Bool {
        get { !Hardware.hasTouchBar || (UserDefaults.standard.object(forKey: "useScreenTop") as? Bool ?? false) }
        set { UserDefaults.standard.set(newValue, forKey: "useScreenTop") }
    }

    @objc private func toggleScreenTop(_ sender: NSMenuItem) {
        useScreenTop.toggle()
        relaunch()
    }

    /// Switching between the Touch Bar and the island takes a fresh start.
    private func relaunch() {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    @objc private func toggleKeep(_ sender: NSMenuItem) {
        keepShowing.toggle()
        sender.state = keepShowing ? .on : .off
        if keepShowing { showBar() }
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier id: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        let item = NSCustomTouchBarItem(identifier: id)
        switch id {
        case mainId: item.view = pageHost
        case navId: item.view = nav
        case escId:
            let b = NSButton(title: "", target: self, action: #selector(focusPressed))
            b.image = NSImage(systemSymbolName: "moon.fill", accessibilityDescription: "Focus")
            b.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
            focusButton = b
            refreshFocus()
            item.view = b
        default: return nil
        }
        return item
    }

    // MARK: Menu bar

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.isVisible = true   // macOS remembers it hidden from the last time Claude wasn't running
        statusItem.button?.image = Self.menuIcon()
        let menu = NSMenu()
        menu.delegate = self
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        // Shown only while an update is waiting.
        updateItem.action = #selector(updateNow)
        updateItem.target = self
        updateItem.isHidden = true
        menu.addItem(updateItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: useScreenTop ? "Show Claude Viernes" : "Show on Touch Bar", action: #selector(showBar), keyEquivalent: "").target = self
        menu.addItem(withTitle: useScreenTop ? "Hide Claude Viernes" : "Hide from Touch Bar", action: #selector(hideBar), keyEquivalent: "").target = self
        if Hardware.hasTouchBar {
            let top = menu.addItem(withTitle: "Show at top of screen instead", action: #selector(toggleScreenTop(_:)), keyEquivalent: "")
            top.target = self
            top.state = useScreenTop ? .on : .off
        }
        if useScreenTop { keepItem.title = "Keep showing" }
        keepItem.action = #selector(toggleKeep(_:))
        keepItem.target = self
        keepItem.state = keepShowing ? .on : .off
        menu.addItem(keepItem)
        let auto = menu.addItem(withTitle: "Pop up when status changes", action: #selector(toggleAuto(_:)), keyEquivalent: "")
        auto.target = self
        auto.state = autoShow ? .on : .off
        let run = menu.addItem(withTitle: "Run slash commands right away", action: #selector(toggleRun(_:)), keyEquivalent: "")
        run.target = self
        run.state = runCommands ? .on : .off
        let only = menu.addItem(withTitle: "Only while Claude is running", action: #selector(toggleOnlyWithClaude(_:)), keyEquivalent: "")
        only.target = self
        only.state = onlyWithClaude ? .on : .off
        let sw = menu.addItem(withTitle: "Sound when Claude needs you", action: #selector(toggleSoundWaiting(_:)), keyEquivalent: "")
        sw.target = self; sw.state = soundWaiting ? .on : .off
        let sd = menu.addItem(withTitle: "Sound when Claude finishes", action: #selector(toggleSoundDone(_:)), keyEquivalent: "")
        sd.target = self; sd.state = soundDone ? .on : .off
        let nt = menu.addItem(withTitle: "Notify when Claude needs you or finishes elsewhere", action: #selector(toggleNotifications(_:)), keyEquivalent: "")
        nt.target = self; nt.state = notifier.enabled ? .on : .off
        let hk = menu.addItem(withTitle: "Shortcuts: ⌃⌥⌘Y Yes · N No · . Stop · J Jump", action: #selector(toggleHotKeys(_:)), keyEquivalent: "")
        hk.target = self; hk.state = hotKeysOn ? .on : .off
        menu.addItem(withTitle: "Edit Quick Replies…", action: #selector(editReplies), keyEquivalent: "").target = self
        // Voice: says when Claude needs you, finishes, or the plan runs low. Built each time it opens
        // (menuNeedsUpdate), so newly downloaded voices show up.
        voiceMenu.delegate = self
        focusItem.action = #selector(toggleFocus)
        focusItem.target = self
        refreshFocus()
        menu.addItem(focusItem)
        let asst = menu.addItem(withTitle: "Assistant: answers to “\(model.assistantName)”", action: #selector(toggleAssistant(_:)), keyEquivalent: "")
        asst.target = self; asst.state = assistantOn ? .on : .off
        let vm = menu.addItem(withTitle: "Voice", action: nil, keyEquivalent: "")
        menu.setSubmenu(voiceMenu, for: vm)
        menu.addItem(.separator())
        let previewMenu = NSMenu()
        for (i, (title, _)) in Self.previews.enumerated() {
            if title.isEmpty { previewMenu.addItem(.separator()); continue }
            let it = previewMenu.addItem(withTitle: title, action: #selector(preview(_:)), keyEquivalent: "")
            it.target = self
            it.tag = i
        }
        let p = menu.addItem(withTitle: "Preview animation", action: nil, keyEquivalent: "")
        menu.setSubmenu(previewMenu, for: p)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        autoUpdateItem.action = #selector(toggleAutoUpdate(_:))
        autoUpdateItem.target = self
        autoUpdateItem.state = updater.automatic ? .on : .off
        menu.addItem(autoUpdateItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Claude Viernes", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        let s = model.scene()
        statusLine.title = "\(s.title.trimmingCharacters(in: CharacterSet(charactersIn: "."))) — \(s.subtitle)"
        refreshUpdateUI()
    }

    // MARK: Updates

    let updater = Updater()
    let updateItem = NSMenuItem(title: "Update Claude Viernes…", action: nil, keyEquivalent: "")
    let autoUpdateItem = NSMenuItem(title: "Check for updates automatically", action: nil, keyEquivalent: "")

    private func refreshUpdateUI() {
        if updater.busy {
            updateItem.title = "Updating Claude Viernes… (it restarts when ready)"
            updateItem.isEnabled = false
        } else if case .available(let n) = updater.state {
            updateItem.title = "Update Claude Viernes… (\(n) new change\(n == 1 ? "" : "s"))"
            updateItem.isEnabled = true
        }
        updateItem.isHidden = !(updater.available || updater.busy)
        // A dot on the menu bar icon while an update is waiting.
        statusItem.button?.image = updater.available ? Self.menuIconWithDot() : Self.menuIcon()
    }

    /// Asks first, then pulls the new version, rebuilds and restarts (install.sh does the restart).
    @objc private func updateNow() {
        let a = NSAlert()
        a.messageText = "Update Claude Viernes?"
        a.informativeText = "It gets the latest version from GitHub (git pull), rebuilds it and restarts. That takes about a minute."
        a.addButton(withTitle: "Update")
        a.addButton(withTitle: "Not Now")
        guard Self.present(a) == .alertFirstButtonReturn else { return }
        updater.update { [weak self] why in
            self?.refreshUpdateUI()
            let e = NSAlert()
            e.messageText = "Claude Viernes couldn't update"
            e.informativeText = why + "\n\nThe full log is in ~/.claude/claudebar/update.log."
                Self.present(e)
        }
        refreshUpdateUI()
    }

    @objc private func checkForUpdates() {
        updater.check { [weak self] state in
            guard let self else { return }
            switch state {
            case .available: self.updateNow()
            case .upToDate:
                let a = NSAlert()
                a.messageText = "Claude Viernes is up to date"
                a.informativeText = self.updater.version.isEmpty ? "" : "You have the latest version (\(self.updater.version))."
                        Self.present(a)
            case .failed(let why):
                let a = NSAlert()
                a.messageText = "Couldn't check for updates"
                a.informativeText = why
                        Self.present(a)
            case .unknown: break
            }
        }
    }

    @objc private func toggleAutoUpdate(_ sender: NSMenuItem) {
        updater.automatic.toggle()
        sender.state = updater.automatic ? .on : .off
    }

    private static func menuIconWithDot() -> NSImage {
        let base = menuIcon()
        let img = NSImage(size: base.size, flipped: true) { r in
            base.draw(in: r)
            NSColor(srgbRed: 1, green: 0.62, blue: 0.2, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: r.maxX - 8, y: 0, width: 8, height: 8)).fill()
            return true
        }
        return img
    }

    var soundWaiting: Bool {
        get { UserDefaults.standard.object(forKey: "soundWaiting") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "soundWaiting") }
    }
    var soundDone: Bool {
        get { UserDefaults.standard.object(forKey: "soundDone") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "soundDone") }
    }
    @objc private func toggleSoundWaiting(_ sender: NSMenuItem) { soundWaiting.toggle(); sender.state = soundWaiting ? .on : .off }
    @objc private func toggleSoundDone(_ sender: NSMenuItem) { soundDone.toggle(); sender.state = soundDone ? .on : .off }

    /// Right side of the status page while Claude asks for permission: Yes / No.
    /// Anywhere else (and at any other time) a tap jumps to the session.
    private func tappedStatus(at pt: CGPoint) -> Bool {
        let right = fullView.bounds.maxX
        model.keepViewing()
        if fullView.showsWorkControls, pt.x >= WorkControls.stopRect(fullView.bounds).minX - 4 {
            tappedStop()
            return true
        }
        // Context nearly full: /compact, in the session the bar is about.
        if fullView.compactPct != nil, pt.x >= CompactButton.rect(fullView.bounds).minX - 4 {
            compactFocusSession()
            return true
        }
        // The subtitle names a file ("Editing main.swift"): open it. A finished turn's changes: its diff.
        if !fullView.showingDetails, pt.x >= fullView.subtitleMinX() - 6, pt.x < right - fullView.rightReserve {
            if let t = model.turnFiles() {
                TurnDiff.open(files: t.files, hostBundleId: t.host)
                return true
            }
            if let f = model.fileToOpen() {
                EditorOpener.open(f.path, hostBundleId: f.host)
                return true
            }
        }
        guard model.mood == .waiting, pt.x > right - QuickGauges.width - 8 else { return false }
        answerPermission(approve: pt.x < right - QuickGauges.width / 2)
        return true
    }

    /// Types /compact and Return in the session the bar is about.
    private func compactFocusSession() {
        guard let sid = model.focusSession?.id else { return }
        deliver("/compact", run: true, to: model.hostApp(sessionId: sid))
    }

    /// ⏹: the first tap asks ("Stop?"), a second one within 3 s presses Esc in the working session,
    /// which interrupts Claude, as if you'd pressed it yourself.
    private func tappedStop() {
        guard fullView.stopArmed else {
            fullView.stopArmedUntil = CACurrentMediaTime() + 3
            fullView.advance()
            return
        }
        fullView.stopArmedUntil = 0
        fullView.advance()
        guard let sid = model.shownWorking.max(by: { $0.updated < $1.updated })?.id else { return }
        press(53, inSession: sid)
    }

    /// Answers the permission prompt of the waiting session: Return approves, Esc rejects.
    private func answerPermission(approve: Bool) {
        guard let sid = model.waitingSessionId else { return }
        press(approve ? 36 : 53, inSession: sid)
    }

    /// Answers one session's permission prompt (sessions page, notifications), if it's still asking.
    private func answer(sessionId sid: String, approve: Bool) {
        guard model.waiting.contains(where: { $0.id == sid }) else { NSSound.beep(); return }
        press(approve ? 36 : 53, inSession: sid)
    }

    /// Shows an alert in front of every window and waits for the answer. An accessory app (no Dock
    /// icon) isn't brought forward by the old activate call on macOS 14+, and the alert stayed behind
    /// other windows, with the app waiting on it: so it floats, and the app asks to come forward.
    @discardableResult
    static func present(_ alert: NSAlert) -> NSApplication.ModalResponse {
        alert.layout()
        alert.window.level = .modalPanel
        alert.window.collectionBehavior.insert(.canJoinAllSpaces)
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        alert.window.center()
        alert.window.orderFrontRegardless()
        return alert.runModal()
    }

    /// Closes a session, confirmed on the bar. Claude Code quits there; /resume brings it back.
    private func confirmClose(_ chip: SessionChip) {
        if !model.close(sessionId: chip.id) { NSSound.beep() }   // its Claude Code was already gone: the entry goes anyway
        model.tick()
        sessionsPage.setChips(model.sessionChips())
    }

    // MARK: Notifications

    let notifier = Notifier()
    private var knownWaiting: Set<String>?
    private var knownDone = Set<String>()
    private var lastTrack = 0.0

    /// Notifies when a session finishes, or starts asking in an app you're not looking at, takes the
    /// notification away once it's answered, and warns once per 5-hour window at 90% used.
    private func trackSessions() {
        let now = CACurrentMediaTime()
        guard now - lastTrack >= 0.5 else { return }
        lastTrack = now
        let waitingNow = Set(model.waiting.map(\.id)), doneNow = Set(model.done.map(\.id))
        defer { knownWaiting = waitingNow; knownDone = doneNow }
        guard let known = knownWaiting else { return }   // just started: what's already there isn't news
        if FocusMode.timerOn { focusDone += doneNow.subtracting(knownDone).map { model.project($0) } }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        func lookingAt(_ sid: String) -> Bool { model.hostApp(sessionId: sid)?.processIdentifier == front }
        for sid in waitingNow.subtracting(known) {
            guard let s = model.session(sid) else { continue }
            // A turn you started by voice: ask out loud, and listen for "sí" / "no".
            if voiceTurns.contains(sid) {
                let what = StatusModel.permissionLabel(tool: s.tool, detail: s.detail).replacingOccurrences(of: "$ ", with: "")
                Voice.say(Voice.language == "es" ? "Claude pide permiso para: \(what). ¿Le digo que sí?" : "Claude asks to: \(what). Shall I allow it?",
                          force: true) { [weak self] in self?.listener.listenFreely(for: 10) }
                continue
            }
            // Said out loud even while you look at it (you may be looking away); notified only if elsewhere.
            Voice.needsYou(project: model.project(sid), tool: s.tool, detail: s.detail)
            guard !lookingAt(sid) else { continue }
            let what = s.tool.isEmpty ? "Claude is asking for permission" : "Allow? " + StatusModel.permissionLabel(tool: s.tool, detail: s.detail)
            notifier.needsYou(sessionId: sid, project: model.project(sid), what: what)
        }
        for sid in known.subtracting(waitingNow) { notifier.clear(sessionId: sid) }
        // A turn you started by voice: read Claude's answer out, then listen for what you say next.
        let readOut = doneNow.subtracting(knownDone).intersection(voiceTurns)
        for sid in readOut {
            voiceTurns.remove(sid)
            let reply = model.details(sessionId: sid)?.lastText ?? ""
            let text = reply.isEmpty ? (Voice.language == "es" ? "Claude terminó." : "Claude is done.") : StatusModel.oneLine(reply, max: 700)
            Voice.say(text, force: true) { [weak self] in self?.listener.listenFreely(for: 10) }
        }
        for sid in doneNow.subtracting(knownDone) {
            guard let s = model.session(sid) else { continue }
            // Claude's own words, if it said anything this turn.
            let d = model.details(sessionId: sid)
            let said = (d?.lastTextAt).map { $0.timeIntervalSince1970 >= s.workStart - 1 } ?? false
            notifier.finished(sessionId: sid, project: model.project(sid), summary: model.turnSummary(s),
                              reply: said ? d?.lastText ?? "" : "")
            // Notified always; said out loud only when you're elsewhere and its answer isn't being read out.
            guard !lookingAt(sid), !readOut.contains(sid) else { continue }
            let files = s.workStart > 0 ? model.details(sessionId: sid)?.changes(since: Date(timeIntervalSince1970: s.workStart - 1))?.files : nil
            Voice.finished(project: model.project(sid), files: files)
        }
        // The 5-hour limit: once per window, at 90%.
        if let u = model.accountUsage(), let pct = u.fiveHour, pct >= 90, let reset = u.fiveReset,
           UserDefaults.standard.double(forKey: "usageAlertReset") != reset {
            UserDefaults.standard.set(reset, forKey: "usageAlertReset")
            notifier.note(id: "usage", title: "5-hour limit \(Int(pct.rounded()))% used",
                          body: "It resets in \(DetailsRenderer.resetIn(reset)).")
            Voice.usage(Int(pct.rounded()))
        }
    }

    // MARK: Listening: dictation and the assistant

    let listener = SpeechListener()
    /// Sessions working on something you asked by voice: their answer is read out.
    private var voiceTurns = Set<String>()

    /// The assistant listens for its name ("Viernes") while this is on. Off by default: the
    /// microphone stays open while it listens.
    var assistantOn: Bool {
        get { UserDefaults.standard.bool(forKey: "assistant.on") }
        set { UserDefaults.standard.set(newValue, forKey: "assistant.on") }
    }

    private func setupListener() {
        listener.onHeard = { [weak self] heard in
            self?.model.listening = heard
            self?.fullView.advance()
        }
        listener.onDictation = { [weak self] text in self?.sendToFocus(text) }
        listener.onCommand = { [weak self] text in self?.handleAssistant(text) }
        updateWake()
    }

    /// Listening for the name only while it's on, Claude is around and the screen is on.
    private func updateWake() {
        listener.setWake(assistantOn && !asleep && !displayOff && SpeechListener.authorized)
    }

    private func startDictation() {
        guard SpeechListener.authorized else {
            SpeechListener.authorize { [weak self] ok in
                if !ok { Voice.say(Voice.language == "es" ? "Necesito permiso de micrófono y de reconocimiento de voz, en Ajustes del Sistema, Privacidad."
                                   : "I need microphone and speech recognition access, in System Settings, Privacy.", force: true) }
                self?.updateWake()
            }
            return
        }
        listener.startHold()
    }

    /// Sends a message to the session the bar is about (dictation, "tell it ...").
    private func sendToFocus(_ text: String) {
        let app = model.focusSession.flatMap { model.hostApp(sessionId: $0.id) } ?? model.commandTarget().app
        deliver(text, run: true, to: app)
    }

    @objc private func toggleAssistant(_ sender: NSMenuItem) {
        assistantOn.toggle()
        sender.state = assistantOn ? .on : .off
        guard assistantOn else { updateWake(); return }
        SpeechListener.authorize { [weak self] ok in
            guard let self else { return }
            self.updateWake()
            let es = Voice.language == "es"
            Voice.say(ok ? (es ? "Hola, soy \(self.model.assistantName). Llámame por mi nombre." : "Hi, I'm \(self.model.assistantName). Call me by my name.")
                         : (es ? "Necesito permiso de micrófono y de reconocimiento de voz." : "I need microphone and speech recognition access."), force: true)
        }
    }

    /// What the assistant does with what you said after its name.
    private func handleAssistant(_ said: String) {
        let es = Voice.language == "es"
        // Answered: keep listening a few seconds without the name, so the conversation goes on.
        func say(_ s: String) { Voice.say(s, force: true) { [weak self] in self?.listener.listenFreely() } }
        switch AssistantIntent.parse(said, waiting: model.mood == .waiting) {
        case .status: say(statusSpeech())
        case .approve:
            guard model.mood == .waiting else { say(es ? "No hay nada que aprobar." : "Nothing to approve."); return }
            answerPermission(approve: true); say(es ? "Aprobado." : "Approved.")
        case .deny:
            guard model.mood == .waiting else { say(es ? "No hay nada que rechazar." : "Nothing to deny."); return }
            answerPermission(approve: false); say(es ? "Rechazado." : "Denied.")
        case .stop:
            guard let sid = model.shownWorking.max(by: { $0.updated < $1.updated })?.id else { say(es ? "Claude no está trabajando." : "Claude isn't working."); return }
            press(53, inSession: sid); say(es ? "Detenido." : "Stopped.")
        case .context:
            if let p = model.focusContextPct() { say(es ? "Llevas el \(Int(p)) por ciento del contexto." : "\(Int(p)) percent of the context is used.") }
            else { say(es ? "No sé cuánto contexto llevas." : "I don't know the context yet.") }
        case .usage:
            if let u = model.accountUsage(), let f = u.fiveHour {
                var text = es ? "Llevas el \(Int(f)) por ciento del límite de cinco horas" : "\(Int(f)) percent of the five-hour limit is used"
                if let w = u.week { text += es ? ", y el \(Int(w)) por ciento de la semana." : ", and \(Int(w)) percent of the week." }
                say(text)
            } else { say(es ? "No tengo datos del plan todavía." : "No plan usage yet.") }
        case .readReply:
            let text = model.detailInfo().0?.lastText ?? ""
            say(text.isEmpty ? (es ? "Claude no ha dicho nada todavía." : "Claude hasn't said anything yet.") : StatusModel.oneLine(text, max: 400))
        case .sessions:
            let n = model.sessions.count, w = model.waiting.count
            say(es ? "Hay \(n) \(n == 1 ? "sesión" : "sesiones")\(w > 0 ? ", y \(w) te \(w == 1 ? "necesita" : "necesitan")" : "")."
                   : "\(n) session\(n == 1 ? "" : "s")\(w > 0 ? ", \(w) need you" : "").")
        case .send(let msg):
            guard let sid = model.focusSession?.id else { say(es ? "No hay ninguna sesión de Claude abierta." : "No Claude session is open."); return }
            sendToFocus(msg)
            voiceTurns.insert(sid)   // when Claude answers, read it out
            Voice.say(es ? "Se lo digo." : "Telling Claude.", force: true)
        }
    }

    /// "Working in claude-viernes for 5 minutes. Task 2 of 5: adding the stop button. Now editing main.swift."
    private func statusSpeech() -> String {
        let es = Voice.language == "es"
        let sid = model.focusSession?.id
        let project = sid.map { model.project($0) } ?? ""
        let place = project.isEmpty ? "" : (es ? " en \(project)" : " in \(project)")
        switch model.mood {
        case .idle:
            return es ? "Todo listo. Claude está esperando tu mensaje." : "All set. Claude is waiting for your prompt."
        case .waiting:
            guard let s = model.shownWaiting.max(by: { $0.updated < $1.updated }) else { return "" }
            let what = StatusModel.permissionLabel(tool: s.tool, detail: s.detail).replacingOccurrences(of: "$ ", with: "")
            return es ? "Claude te necesita\(place). Pide permiso para: \(what)." : "Claude needs you\(place). It asks to: \(what)."
        case .done:
            guard let s = model.shownDone.max(by: { $0.since < $1.since }) else { return "" }
            let files = s.workStart > 0 ? model.details(sessionId: s.id)?.changes(since: Date(timeIntervalSince1970: s.workStart - 1))?.files : nil
            let n = files.map { es ? " Cambió \($0) \($0 == 1 ? "archivo" : "archivos")." : " It changed \($0) file\($0 == 1 ? "" : "s")." } ?? ""
            return (es ? "Terminó\(place)." : "It's done\(place).") + n
        case .working:
            guard let s = model.shownWorking.max(by: { $0.updated < $1.updated }) else { return "" }
            let mins = Int(max(0, Date().timeIntervalSince1970 - s.workStart) / 60)
            var text = es ? "Trabajando\(place) hace \(mins < 1 ? "menos de un minuto" : mins == 1 ? "un minuto" : "\(mins) minutos")."
                          : "Working\(place) for \(mins < 1 ? "less than a minute" : mins == 1 ? "a minute" : "\(mins) minutes")."
            if let p = model.detailInfo().0?.taskProgress {
                text += es ? " Tarea \(p.done + 1) de \(p.total): \(p.current)." : " Task \(p.done + 1) of \(p.total): \(p.current)."
            }
            text += " " + Voice.activity(tool: s.tool, detail: s.detail)
            return text
        }
    }

    // MARK: Keyboard shortcuts

    var hotKeysOn: Bool {
        get { UserDefaults.standard.object(forKey: "hotKeys") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "hotKeys") }
    }

    /// ⌃⌥⌘Y Yes, ⌃⌥⌘N No, ⌃⌥⌘. Stop, ⌃⌥⌘J jump to the session: from any app.
    private func setupHotKeys() {
        HotKeys.unregisterAll()
        guard hotKeysOn else { return }
        HotKeys.register(kVK_ANSI_Y) { [weak self] in
            guard let self, self.model.mood == .waiting else { NSSound.beep(); return }
            self.answerPermission(approve: true)
        }
        HotKeys.register(kVK_ANSI_N) { [weak self] in
            guard let self, self.model.mood == .waiting else { NSSound.beep(); return }
            self.answerPermission(approve: false)
        }
        HotKeys.register(kVK_ANSI_Period) { [weak self] in
            guard let self, let sid = self.model.shownWorking.max(by: { $0.updated < $1.updated })?.id else { NSSound.beep(); return }
            self.press(53, inSession: sid)
        }
        HotKeys.register(kVK_ANSI_J) { [weak self] in self?.model.activateFocusApp() }
    }

    @objc private func toggleHotKeys(_ sender: NSMenuItem) {
        hotKeysOn.toggle()
        sender.state = hotKeysOn ? .on : .off
        setupHotKeys()
    }

    @objc private func toggleNotifications(_ sender: NSMenuItem) {
        notifier.enabled.toggle()
        sender.state = notifier.enabled ? .on : .off
    }

    let voiceMenu = NSMenu()

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === voiceMenu else { return }
        menu.removeAllItems()
        let on = menu.addItem(withTitle: "Speak", action: #selector(toggleVoice(_:)), keyEquivalent: "")
        on.target = self; on.state = Voice.enabled ? .on : .off
        menu.addItem(.separator())
        for (title, code) in [("Español", "es"), ("English", "en")] {
            let it = menu.addItem(withTitle: title, action: #selector(voiceLanguage(_:)), keyEquivalent: "")
            it.target = self; it.representedObject = code; it.state = Voice.language == code ? .on : .off
        }
        menu.addItem(.separator())
        let current = Voice.choice
        let auto = menu.addItem(withTitle: "Best available (\(Voice.best()?.name ?? "none"))", action: #selector(pickVoice(_:)), keyEquivalent: "")
        auto.target = self; auto.representedObject = ""; auto.state = current == nil ? .on : .off
        let sys = menu.addItem(withTitle: "System voice (Siri, if chosen in Spoken Content)", action: #selector(pickVoice(_:)), keyEquivalent: "")
        sys.target = self; sys.representedObject = "system"; sys.state = current == "system" ? .on : .off
        for v in Voice.voices().prefix(14) {
            let it = menu.addItem(withTitle: "\(v.name) · \(v.language) · \(Voice.qualityName(v))", action: #selector(pickVoice(_:)), keyEquivalent: "")
            it.target = self; it.representedObject = v.identifier; it.state = current == v.identifier ? .on : .off
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Test the Voice", action: #selector(testVoice), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Get Better Voices… (Premium, Siri)", action: #selector(getVoices), keyEquivalent: "").target = self
    }

    @objc private func pickVoice(_ sender: NSMenuItem) {
        let id = sender.representedObject as? String ?? ""
        Voice.choice = id.isEmpty ? nil : id
        Voice.test()
    }

    @objc private func getVoices() { Voice.openVoiceSettings() }

    @objc private func toggleVoice(_ sender: NSMenuItem) {
        Voice.enabled.toggle()
        sender.state = Voice.enabled ? .on : .off
        if Voice.enabled { Voice.test() }
    }

    @objc private func voiceLanguage(_ sender: NSMenuItem) {
        guard let code = sender.representedObject as? String else { return }
        Voice.language = code
        Voice.choice = nil   // the best voice for the new language
        Voice.test()
    }

    @objc private func testVoice() { Voice.test() }

    @objc private func editReplies() {
        QuickReplies.ensureFile()
        NSWorkspace.shared.open(QuickReplies.url)
    }

    /// Brings a session to the front, then presses a key in it (36 Return, 53 Esc).
    private func press(_ key: CGKeyCode, inSession sid: String) {
        guard KeyTyper.allowed else { KeyTyper.requestAccess(); return }
        model.activate(sessionId: sid)
        let target = model.hostApp(sessionId: sid)
        func attempt(_ n: Int) {
            let front = NSWorkspace.shared.frontmostApplication
            if let target, front?.processIdentifier == target.processIdentifier {
                // Give the app a moment to show the chat (and its permission card) before the key.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { KeyTyper.press(key) }
            } else if n < 30 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { attempt(n + 1) }
            }
        }
        attempt(0)
    }

    @objc private func toggleAuto(_ sender: NSMenuItem) {
        autoShow.toggle()
        sender.state = autoShow ? .on : .off
    }

    @objc private func toggleRun(_ sender: NSMenuItem) {
        runCommands.toggle()
        sender.state = runCommands ? .on : .off
    }

    private static let previews: [(String, (Mood, StatusModel.PreviewExtras))] = {
        typealias X = StatusModel.PreviewExtras
        return [
            ("Idle", (.idle, X())),
            ("Sleeping (night)", (.idle, X(night: true))),
            ("Needs you", (.waiting, X())),
            ("", (.idle, X())),
            ("Working: building", (.working, X(activity: .build))),
            ("Working: reading", (.working, X(activity: .read))),
            ("Working: writing", (.working, X(activity: .write))),
            ("Working: command", (.working, X(activity: .command))),
            ("Working: web", (.working, X(activity: .web))),
            ("Working: searching", (.working, X(activity: .search))),
            ("Working: subagents", (.working, X(activity: .agent))),
            ("Working: thinking", (.working, X(activity: .think))),
            ("Oops: a command failed", (.working, X(activity: .command, oops: true))),
            ("Coffee break (10+ min)", (.working, X(activity: .command, workSecs: 650))),
            ("Tired and sweating (30+ min, context full)", (.working, X(activity: .build, heavy: true, workSecs: 1900))),
            ("", (.idle, X())),
            ("Done", (.done, X())),
            ("Done: commit", (.done, X(celebration: .commit))),
            ("Done: push", (.done, X(celebration: .push))),
            ("Done: tests", (.done, X(celebration: .tests))),
        ]
    }()

    @objc private func preview(_ sender: NSMenuItem) {
        guard Self.previews.indices.contains(sender.tag) else { return }
        let (m, extras) = Self.previews[sender.tag].1
        showBar()
        setPage(.status)
        model.startPreview(m, extras: extras)
        island?.peek(m == .done ? 20 : 12)   // open the island for as long as the preview plays
    }

    private static func menuIcon() -> NSImage {
        let img = NSImage(size: NSSize(width: 26, height: 18), flipped: true) { r in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            Renderer.draw(c, bounds: r.insetBy(dx: 0, dy: 0), scene: Scene(mood: .idle, t: 0, title: "", subtitle: ""), compact: true)
            return true
        }
        return img
    }
}

// `TouchbarClaude --version` style CLI flags are not needed; just run the app.
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
