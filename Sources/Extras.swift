import Cocoa
import Carbon.HIToolbox
import UserNotifications
import AVFoundation

// MARK: - Focus (Do Not Disturb and the other Focus modes)

/// Whether a Focus is on, turned on by hand (Control Centre, a shortcut). macOS keeps those in
/// ~/Library/DoNotDisturb/DB/Assertions.json, readable without any permission. Scheduled Focus
/// times aren't there; notifications still respect them, macOS sees to that.
enum FocusMode {
    private static var cache: (stamp: Date?, on: Bool) = (nil, false)
    private static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/DoNotDisturb/DB/Assertions.json")

    /// Claude Viernes's own focus (the key on the left of the Touch Bar, or the menu): quiet until then.
    static var until: Date?
    static var timerOn: Bool { until.map { $0 > Date() } ?? false }

    /// A Focus of macOS, or Claude Viernes's own: no voice, sounds or notifications meanwhile.
    static var isOn: Bool { timerOn || systemOn }

    static var systemOn: Bool {
        let stamp = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        if let s = cache.stamp, s == stamp { return cache.on }
        var on = false
        if let data = try? Data(contentsOf: url),
           let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let records = o["data"] as? [[String: Any]] {
            on = records.contains { !(($0["storeAssertionRecords"] as? [Any]) ?? []).isEmpty }
        }
        cache = (stamp, on)
        return on
    }
}

// MARK: - Notifications, with Allow / Deny right in them

final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    /// A session's permission answered from a notification: (session, approve).
    var onAnswer: ((String, Bool) -> Void)?
    /// A notification clicked: jump to its session.
    var onOpen: ((String) -> Void)?

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "notifications") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "notifications"); if newValue { authorize() } }
    }

    /// Notifications need a real app bundle (not a bare binary, as in tests).
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    }

    func start() {
        guard let center else { return }
        center.delegate = self
        let allow = UNNotificationAction(identifier: "allow", title: "Allow", options: [])
        let deny = UNNotificationAction(identifier: "deny", title: "Deny", options: [.destructive])
        center.setNotificationCategories([UNNotificationCategory(identifier: "permission", actions: [allow, deny],
                                                                  intentIdentifiers: [], options: [])])
        if enabled { authorize() }
    }

    private func authorize() {
        center?.requestAuthorization(options: [.alert]) { _, _ in }
    }

    /// Claude asks for permission in a session you're not looking at.
    func needsYou(sessionId sid: String, project: String, what: String) {
        post(id: "wait-\(sid)", title: project.isEmpty ? "Claude needs you" : "Claude needs you · \(project)",
             body: what, category: "permission", sid: sid)
    }

    /// Claude finished in a session you're not looking at.
    /// Says what Claude said (the first line of its reply), with the turn's summary above it.
    func finished(sessionId sid: String, project: String, summary: String, reply: String = "") {
        let line = reply.components(separatedBy: .newlines).map { StatusModel.oneLine($0, max: 140) }.first { !$0.isEmpty }
        post(id: "done-\(sid)", title: project.isEmpty ? "Claude is done" : "Claude is done · \(project)",
             subtitle: line == nil ? "" : summary, body: line ?? summary, category: nil, sid: sid)
    }

    func note(id: String, title: String, body: String) {
        post(id: id, title: title, body: body, category: nil, sid: nil)
    }

    /// The question was answered (here or in the session itself): take its notification away.
    func clear(sessionId sid: String) {
        center?.removeDeliveredNotifications(withIdentifiers: ["wait-\(sid)"])
    }

    private func post(id: String, title: String, subtitle: String = "", body: String, category: String?, sid: String?) {
        guard enabled, !FocusMode.timerOn, let center else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.subtitle = subtitle
        c.body = body
        if let category { c.categoryIdentifier = category }
        if let sid { c.userInfo = ["sid": sid] }
        // No sound: the app plays its own (and stays quiet while a Focus is on).
        center.add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let sid = response.notification.request.content.userInfo["sid"] as? String
        DispatchQueue.main.async { [weak self] in
            guard let sid else { return }
            switch response.actionIdentifier {
            case "allow": self?.onAnswer?(sid, true)
            case "deny": self?.onAnswer?(sid, false)
            case UNNotificationDefaultActionIdentifier: self?.onOpen?(sid)
            default: break
            }
        }
        done()
    }
}

// MARK: - Global keyboard shortcuts (Carbon hot keys: no permission needed)

enum HotKeys {
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var refs: [EventHotKeyRef] = []
    private static var installed = false

    /// ⌃⌥⌘ plus a key: few apps use all three, so they rarely clash with anything.
    static let modifiers = UInt32(cmdKey | optionKey | controlKey)

    static func register(_ keyCode: Int, _ action: @escaping () -> Void) {
        installIfNeeded()
        let id = UInt32(handlers.count + 1)
        var ref: EventHotKeyRef?
        let hkid = EventHotKeyID(signature: OSType(0x434C4244), id: id)   // "CLBD"
        guard RegisterEventHotKey(UInt32(keyCode), modifiers, hkid, GetApplicationEventTarget(), 0, &ref) == noErr,
              let ref else { return }
        handlers[id] = action
        refs.append(ref)
    }

    static func unregisterAll() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        handlers = [:]
    }

    private static func installIfNeeded() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            HotKeys.handlers[hk.id]?()
            return noErr
        }, 1, &spec, nil, nil)
    }
}

// MARK: - Quick replies (the "/" page's ready-made messages)

enum QuickReplies {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/claudebar/replies.txt")

    /// One message per line in ~/.claude/claudebar/replies.txt (lines starting with # are notes).
    static func load() -> [String] {
        ensureFile()
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .prefix(12).map { String($0.prefix(120)) }
    }

    static func ensureFile() {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? """
        # Claude Viernes quick replies: one message per line, sent to Claude with one tap
        # from the "/" page. Lines starting with # are ignored.
        continue
        commit this
        run the tests
        explain what you changed

        """.write(to: url, atomically: true, encoding: .utf8)
    }
}

// MARK: - Permission mode (Shift+Tab cycles it in Claude Code)

enum PermissionMode {
    /// The order Shift+Tab goes through (bypass only when it was turned on for the session).
    static let cycle = ["default", "acceptEdits", "plan"]

    static func label(_ mode: String) -> String {
        switch mode {
        case "default": return "Ask"
        case "acceptEdits": return "Auto-edit"
        case "plan": return "Plan"
        case "bypassPermissions": return "Bypass"
        case "": return "Mode"
        default: return mode
        }
    }

    /// What the mode will be after one Shift+Tab (a guess until the next hook says).
    static func next(_ mode: String) -> String {
        guard let i = cycle.firstIndex(of: mode) else { return "default" }
        return cycle[(i + 1) % cycle.count]
    }
}

// MARK: - The diff of a turn, opened in your editor

enum TurnDiff {
    /// `git diff` of the files a turn changed (new files in full), saved as a .diff and opened in
    /// your editor. Runs off the main thread; with no git (or no changes left) it opens the last file.
    static func open(files: [String], hostBundleId: String?) {
        guard let last = files.last else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let dir = (last as NSString).deletingLastPathComponent
            let top = run(["git", "-C", dir, "rev-parse", "--show-toplevel"]).out.trimmingCharacters(in: .whitespacesAndNewlines)
            var diff = ""
            if !top.isEmpty {
                let unique = Array(NSOrderedSet(array: files)) as? [String] ?? files
                diff = run(["git", "-C", top, "diff", "HEAD", "--"] + unique).out
                let untracked = run(["git", "-C", top, "ls-files", "--others", "--exclude-standard", "--"] + unique).out
                for f in untracked.split(separator: "\n") {
                    diff += run(["git", "-C", top, "diff", "--no-index", "--", "/dev/null", String(f)]).out
                }
            }
            DispatchQueue.main.async {
                guard !diff.isEmpty else { EditorOpener.open(last, hostBundleId: hostBundleId); return }
                let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("com.touchbarclaude.app")
                try? FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
                let name = top.isEmpty ? "turn" : (top as NSString).lastPathComponent
                let out = caches.appendingPathComponent("\(name)-last-turn.diff")
                do {
                    try diff.write(to: out, atomically: true, encoding: .utf8)
                    EditorOpener.open(out.path, hostBundleId: hostBundleId)
                } catch {
                    EditorOpener.open(last, hostBundleId: hostBundleId)
                }
            }
        }
    }

    private static func run(_ args: [String]) -> (status: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

// MARK: - Voice: Claude Viernes says what's happening (macOS's `say`, with your system voices)

enum Voice {
    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "voice.on") }
        set { UserDefaults.standard.set(newValue, forKey: "voice.on") }
    }
    /// "es" or "en": the phrases' language (default: the Mac's own language).
    static var language: String {
        get { UserDefaults.standard.string(forKey: "voice.language")
              ?? (Locale.preferredLanguages.first?.hasPrefix("es") == true ? "es" : "en") }
        set { UserDefaults.standard.set(newValue, forKey: "voice.language") }
    }
    private static var es: Bool { language == "es" }

    /// The chosen voice: an identifier, "system" (the Spoken Content voice, a Siri voice if you pick
    /// one there: spoken with `say`), or nil for the best one installed for the language.
    static var choice: String? {
        get { UserDefaults.standard.string(forKey: "voice.id") }
        set { UserDefaults.standard.set(newValue, forKey: "voice.id") }
    }

    private static let synth = AVSpeechSynthesizer()
    private static let watcher = SpeechWatcher()
    private static var sayProcess: Process?
    private static var finished: (() -> Void)?

    /// Speaking right now (the listener ignores what it hears meanwhile: that's its own voice).
    static var speaking: Bool { synth.isSpeaking || sayProcess?.isRunning == true }

    /// Says it, cutting off whatever it was still saying, then calls `then` once it's done. Quiet
    /// while a Focus is on (unless forced: an answer you asked for).
    static func say(_ text: String, force: Bool = false, then: (() -> Void)? = nil) {
        guard force || (enabled && !FocusMode.isOn) else { return }
        finished = nil
        synth.stopSpeaking(at: .immediate)
        sayProcess?.terminate()
        finished = then
        if choice == "system" {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            p.arguments = [text]
            p.terminationHandler = { _ in DispatchQueue.main.async { Voice.done() } }
            try? p.run()
            sayProcess = p
            return
        }
        synth.delegate = watcher
        let u = AVSpeechUtterance(string: text)
        u.voice = choice.flatMap { AVSpeechSynthesisVoice(identifier: $0) } ?? best()
        synth.speak(u)
    }

    /// Posted when it stops speaking: the listener starts afresh, without what it heard of its own voice.
    static let didFinishSpeaking = Notification.Name("Voice.didFinishSpeaking")

    fileprivate static func done() {
        NotificationCenter.default.post(name: didFinishSpeaking, object: nil)
        let f = finished
        finished = nil
        f?()
    }

    private final class SpeechWatcher: NSObject, AVSpeechSynthesizerDelegate {
        func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
            DispatchQueue.main.async { Voice.done() }
        }
    }

    /// Voices for the language, the most natural first: Premium, then Enhanced, then the small ones;
    /// the old "Eloquence" and novelty voices last (they're the robotic-sounding ones).
    static func voices() -> [AVSpeechSynthesisVoice] {
        let favourites = es ? ["Paulina", "Mónica", "Marisol", "Jorge", "Juan", "Diego"] : ["Ava", "Zoe", "Samantha", "Evan", "Tom"]
        func score(_ v: AVSpeechSynthesisVoice) -> Int {
            let q = v.quality == .premium ? 300 : v.quality == .enhanced ? 200 : 100
            let robotic = v.identifier.contains("eloquence") || v.voiceTraits.contains(.isNoveltyVoice) || v.identifier.contains("speech.synthesis") ? -90 : 0
            let fav = favourites.firstIndex { v.name.hasPrefix($0) }.map { 20 - $0 } ?? 0
            return q + robotic + fav
        }
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { es ? $0.language.hasPrefix("es") : $0.language.hasPrefix("en") }
            .sorted { score($0) > score($1) }
    }

    static func best() -> AVSpeechSynthesisVoice? { voices().first }

    static func qualityName(_ v: AVSpeechSynthesisVoice) -> String {
        if v.identifier.contains("eloquence") || v.voiceTraits.contains(.isNoveltyVoice) { return "robotic" }
        switch v.quality {
        case .premium: return "Premium"
        case .enhanced: return "Enhanced"
        default: return "compact"
        }
    }

    /// System Settings → Accessibility → Spoken Content, where better voices are downloaded
    /// (System voice → Manage Voices…).
    static func openVoiceSettings() {
        for s in ["x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent",
                  "x-apple.systempreferences:com.apple.preference.universalaccess?SpeakableItems"] {
            if let url = URL(string: s), NSWorkspace.shared.open(url) { return }
        }
    }

    // MARK: What it says

    /// "Claude needs you in syntra. It wants to run npm test."
    static func needsYou(project: String, tool: String, detail: String) {
        let file = (detail as NSString).lastPathComponent
        let cmd = detail.hasPrefix("$ ") ? String(detail.dropFirst(2)) : detail
        let short = cmd.split(separator: " ").prefix(6).joined(separator: " ")   // the start of a long command is enough
        let host = URL(string: detail)?.host ?? detail
        let what: String
        switch tool {
        case "Bash": what = es ? "ejecutar \(short)" : "run \(short)"
        case "Edit", "MultiEdit", "NotebookEdit": what = es ? "editar \(file)" : "edit \(file)"
        case "Write": what = es ? "crear \(file)" : "write \(file)"
        case "Read": what = es ? "leer \(file)" : "read \(file)"
        case "WebFetch": what = es ? "abrir \(host)" : "open \(host)"
        case "WebSearch": what = es ? "buscar en la web" : "search the web"
        case "": what = ""
        default:
            let name = tool.hasPrefix("mcp__") ? tool.dropFirst(5).components(separatedBy: "__").joined(separator: " ") : tool
            what = es ? "usar \(name)" : "use \(name)"
        }
        let place = project.isEmpty ? "" : (es ? " en \(project)" : " in \(project)")
        say(es ? "Claude te necesita\(place)." + (what.isEmpty ? "" : " Quiere \(what).")
               : "Claude needs you\(place)." + (what.isEmpty ? "" : " It wants to \(what)."))
    }

    /// "Done in claude-viernes. 3 files changed."
    static func finished(project: String, files: Int?) {
        let place = project.isEmpty ? "" : (es ? " en \(project)" : " in \(project)")
        var text = es ? "Listo\(place)." : "Done\(place)."
        if let n = files, n > 0 {
            text += es ? (n == 1 ? " Un archivo cambiado." : " \(n) archivos cambiados.")
                       : (n == 1 ? " One file changed." : " \(n) files changed.")
        }
        say(text)
    }

    /// What Claude is doing now, to be said: "Now editing main.swift."
    static func activity(tool: String, detail: String) -> String {
        let file = (detail as NSString).lastPathComponent
        let d = !detail.isEmpty
        switch tool {
        case "Edit", "MultiEdit", "NotebookEdit", "Write": return es ? "Ahora está editando \(d ? file : "archivos")." : "Now editing \(d ? file : "files")."
        case "Read": return es ? "Ahora está leyendo \(d ? file : "archivos")." : "Now reading \(d ? file : "files")."
        case "Bash": return es ? "Ahora está ejecutando un comando." : "Now running a command."
        case "Grep", "Glob": return es ? "Ahora está buscando en el código." : "Now searching the code."
        case "WebFetch", "WebSearch": return es ? "Ahora está buscando en la web." : "Now browsing the web."
        case "Task", "Agent": return es ? "Ahora tiene subagentes trabajando." : "Now running subagents."
        case "": return es ? "Ahora está pensando." : "Now thinking."
        default: return es ? "Ahora está usando una herramienta." : "Now using a tool."
        }
    }

    static func usage(_ pct: Int) {
        say(es ? "Ojo: llevas el \(pct) por ciento del límite de cinco horas." : "Heads up: \(pct) percent of your five-hour limit is used.")
    }

    static func test() {
        say(es ? "Hola, soy Claude Viernes. Te aviso cuando Claude te necesite o termine." :
                 "Hi, I'm Claude Viernes. I'll tell you when Claude needs you or finishes.", force: true)
    }
}
