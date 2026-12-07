import Cocoa

/// What we know about one Claude Code session, read from its transcript (.jsonl).
/// Anything that isn't known for sure stays empty, and the details view hides it.
struct SessionDetails: Equatable {
    var model = ""            // e.g. "claude-opus-5-5", from the latest reply
    var effort = ""           // e.g. "medium", from the latest reply
    var contextTokens = 0     // tokens in the context window as of the latest reply
    var lastReply: Date?
    var project = ""
    var branch = ""
    var tasks: [TaskItem] = []   // Claude's task list (TodoWrite, or TaskCreate / TaskUpdate)
    var edits: [FileEdit] = []   // files Claude changed with its edit tools, oldest first (the latest few hundred)
    var lastText = ""            // Claude's latest words (a text block of a reply)
    var lastTextAt: Date?
    var lastCode = ""            // the latest fenced code block Claude wrote

    struct FileEdit: Equatable { var at: Date; var path: String; var added: Int; var removed: Int }

    /// Files changed and lines added / removed since a moment (the start of a turn). nil without edits.
    func changes(since: Date) -> (files: Int, added: Int, removed: Int)? {
        let recent = edits.filter { $0.at >= since }
        guard !recent.isEmpty else { return nil }
        return (Set(recent.map(\.path)).count, recent.reduce(0) { $0 + $1.added }, recent.reduce(0) { $0 + $1.removed })
    }

    var modelName: String { Self.prettyModel(model) }

    struct TaskItem: Equatable {
        var id: String, subject: String, active: String, status: String   // pending, in_progress, completed
    }

    /// Tasks done out of all, and what Claude is on now. nil without a list, or once all are done.
    var taskProgress: (done: Int, total: Int, current: String)? {
        guard tasks.contains(where: { $0.status != "completed" }) else { return nil }
        let now = tasks.first { $0.status == "in_progress" } ?? tasks.first { $0.status != "completed" }
        let current = now.map { $0.status == "in_progress" && !$0.active.isEmpty ? $0.active : $0.subject } ?? ""
        return (tasks.filter { $0.status == "completed" }.count, tasks.count, current)
    }

    /// The model id without its "[1m]" marker or release date ("-20251001", or "@20251001" on Vertex).
    static func baseModel(_ id: String) -> String {
        id.replacingOccurrences(of: "[1m]", with: "")
            .replacingOccurrences(of: "[-@][0-9]{8}$", with: "", options: .regularExpression)
    }

    static func prettyModel(_ id: String) -> String {
        guard id.hasPrefix("claude-") else { return id }
        // The family may come before or after the version: claude-opus-5-5, claude-3-5-sonnet.
        let parts = baseModel(id).dropFirst(7).split(separator: "-").map(String.init)
        let isNumber = { (p: String) in p.allSatisfy { $0.isNumber || $0 == "." } }
        guard let family = parts.first(where: { !isNumber($0) }) else { return id }
        let version = parts.filter { isNumber($0) && $0.count <= 3 }.joined(separator: ".")
        return family.prefix(1).uppercased() + family.dropFirst() + (version.isEmpty ? "" : " " + version)
    }
}

/// Reads transcripts incrementally (only the bytes appended since the last read).
final class TranscriptReader {
    fileprivate struct Cache {
        var offset: UInt64 = 0
        var details = SessionDetails()
        var tail = Data()
        var taskCreates: [String: Int] = [:]   // TaskCreate tool_use id -> index in details.tasks, until its result names the id
    }
    private var cache: [String: Cache] = [:]
    private let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    /// nil until the session's first message, when its transcript is created.
    func details(transcript path: String) -> SessionDetails? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        var c = cache[path] ?? Cache()
        let size = (try? fh.seekToEnd()) ?? 0
        if size < c.offset { c = Cache() }   // file was rewritten
        if size > c.offset {
            try? fh.seek(toOffset: c.offset)
            let new = fh.readDataToEndOfFile()
            c.offset += UInt64(new.count)
            var lines = (c.tail + new).split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
            c.tail = Data(lines.removeLast())   // keep any half-written last line for next time
            for line in lines where !line.isEmpty { apply(Data(line), to: &c) }
        }
        cache[path] = c
        return c.details
    }

    private func apply(_ line: Data, to c: inout Cache) {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        if (obj["isSidechain"] as? Bool) == true { return }   // subagent traffic: not the main context
        if obj["subtype"] as? String == "compact_boundary" { c.details.contextTokens = 0 }   // unknown until the next reply
        if obj["type"] as? String == "user" { applyTaskResult(obj, to: &c); applyEditResult(obj, to: &c); return }
        guard obj["type"] as? String == "assistant", let msg = obj["message"] as? [String: Any],
              let model = msg["model"] as? String, model != "<synthetic>" else { return }   // synthetic: error notices, not replies
        for part in msg["content"] as? [[String: Any]] ?? [] {
            switch part["type"] as? String {
            case "tool_use": applyTaskTool(part, to: &c)
            case "text":
                guard let text = (part["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
                c.details.lastText = String(text.prefix(20_000))
                c.details.lastTextAt = (obj["timestamp"] as? String).flatMap(iso.date)
                if let code = Self.lastCodeBlock(text) { c.details.lastCode = code }
            default: break
            }
        }
        let u = msg["usage"] as? [String: Any] ?? [:]
        let n = { (k: String) in (u[k] as? Int) ?? 0 }
        c.details.model = model
        c.details.effort = obj["effort"] as? String ?? ""
        c.details.lastReply = (obj["timestamp"] as? String).flatMap(iso.date)
        let ctx = n("input_tokens") + n("cache_read_input_tokens") + n("cache_creation_input_tokens")
        if ctx > 0 { c.details.contextTokens = ctx }
    }
}

extension TranscriptReader {
    /// Claude's task list: TodoWrite sends the whole list each time; TaskCreate adds one task
    /// (its id comes back in the result) and TaskUpdate changes one by id.
    fileprivate func applyTaskTool(_ part: [String: Any], to c: inout Cache) {
        guard let input = part["input"] as? [String: Any] else { return }
        let str = { (k: String) in input[k] as? String ?? "" }
        switch part["name"] as? String {
        case "TodoWrite":
            let todos = input["todos"] as? [[String: Any]] ?? []
            c.details.tasks = todos.enumerated().map { i, t in
                SessionDetails.TaskItem(id: "todo\(i)", subject: t["content"] as? String ?? "",
                                        active: t["activeForm"] as? String ?? "", status: t["status"] as? String ?? "pending")
            }
            c.taskCreates = [:]
        case "TaskCreate":
            guard !str("subject").isEmpty else { return }   // without a subject: a background agent, not a task
            // Ids count up from 1: a good guess until the result says.
            c.details.tasks.append(.init(id: "\(c.details.tasks.count + 1)", subject: str("subject"),
                                         active: str("activeForm"), status: "pending"))
            if let use = part["id"] as? String { c.taskCreates[use] = c.details.tasks.count - 1 }
        case "TaskUpdate":
            guard let i = c.details.tasks.firstIndex(where: { $0.id == str("taskId") }) else { return }
            if str("status") == "deleted" { c.details.tasks.remove(at: i); c.taskCreates = [:]; return }
            if !str("status").isEmpty { c.details.tasks[i].status = str("status") }
            if !str("subject").isEmpty { c.details.tasks[i].subject = str("subject") }
            if !str("activeForm").isEmpty { c.details.tasks[i].active = str("activeForm") }
        default: break
        }
    }

    /// The contents of the last ``` fenced block in a message, without its fences.
    static func lastCodeBlock(_ text: String) -> String? {
        let parts = text.components(separatedBy: "```")
        guard parts.count >= 3 else { return nil }
        let block = parts[parts.count % 2 == 1 ? parts.count - 2 : parts.count - 3]   // inside the last closed pair
        var lines = block.components(separatedBy: "\n")
        if let first = lines.first, !first.contains(" ") { lines.removeFirst() }   // the language tag line ("swift", "")
        let code = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
        return code.isEmpty ? nil : code
    }

    /// The result of an Edit / Write: which file, and the lines its patch added and removed
    /// (a new file: all its lines). Edits made by shell commands don't show up here.
    fileprivate func applyEditResult(_ obj: [String: Any], to c: inout Cache) {
        guard let r = obj["toolUseResult"] as? [String: Any], let path = r["filePath"] as? String else { return }
        var added = 0, removed = 0
        if let patch = r["structuredPatch"] as? [[String: Any]], !patch.isEmpty {
            for hunk in patch {
                for line in hunk["lines"] as? [String] ?? [] {
                    if line.hasPrefix("+") { added += 1 } else if line.hasPrefix("-") { removed += 1 }
                }
            }
        } else if r["type"] as? String == "create", let content = r["content"] as? String {
            added = content.split(separator: "\n", omittingEmptySubsequences: false).count
        } else {
            return   // a Read (it has a file too) or nothing changed
        }
        let at = (obj["timestamp"] as? String).flatMap(iso.date) ?? Date()
        c.details.edits.append(.init(at: at, path: path, added: added, removed: removed))
        if c.details.edits.count > 300 { c.details.edits.removeFirst(c.details.edits.count - 300) }
    }

    /// The result of a TaskCreate: the id the new task really got.
    fileprivate func applyTaskResult(_ obj: [String: Any], to c: inout Cache) {
        guard !c.taskCreates.isEmpty, let id = ((obj["toolUseResult"] as? [String: Any])?["task"] as? [String: Any])?["id"] as? String,
              let parts = (obj["message"] as? [String: Any])?["content"] as? [[String: Any]],
              let use = parts.first(where: { $0["tool_use_id"] != nil })?["tool_use_id"] as? String,
              let i = c.taskCreates.removeValue(forKey: use), c.details.tasks.indices.contains(i) else { return }
        c.details.tasks[i].id = id
    }
}

func compactTokens(_ n: Int) -> String {
    if n >= 1_000_000 { return String(format: n % 1_000_000 == 0 ? "%.0fM" : "%.1fM", Double(n) / 1_000_000) }
    if n >= 1000 { return "\(Int((Double(n) / 1000).rounded()))k" }
    return "\(n)"
}

/// Plan usage and context limit for one session, captured by the Touchbar Claude status line.
/// Only Claude Code in Terminal runs a status line, so other sessions have none of this.
struct Limits {
    static let freshFor: Double = 5 * 60   // plan usage is account-wide, so it goes out of date while you work elsewhere

    var fiveHour: Double?, fiveReset: Double?
    var week: Double?, weekReset: Double?
    var contextLimit: Int?

    /// This session's own status line numbers, topped up from other sessions where it has none
    /// (Claude app sessions never run a status line): plan usage is account-wide, so a Terminal
    /// session's fresh numbers hold for every session; the context limit comes from one on the same model.
    static func read(sessionId: String, details d: SessionDetails, now: Date = Date(),
                     dir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/claudebar/status")) -> Limits? {
        var l = own(sessionId: sessionId, details: d, now: now, dir: dir)
        if l?.fiveHour == nil, l?.week == nil, let u = AccountUsage.latest(now: now, dir: dir),
           now.timeIntervalSince(u.at) <= freshFor {
            if l == nil { l = Limits() }
            l?.fiveHour = u.fiveHour; l?.fiveReset = u.fiveReset
            l?.week = u.week; l?.weekReset = u.weekReset
        }
        if l?.contextLimit == nil, d.contextTokens > 0,
           let size = AccountUsage.contextLimit(model: d.model, tokens: d.contextTokens, dir: dir) {
            if l == nil { l = Limits() }
            l?.contextLimit = size
        }
        if l?.contextLimit == nil, d.contextTokens > 0 {   // Claude app sessions: no status line to ask
            if l == nil { l = Limits() }
            l?.contextLimit = DesktopApp.defaultContextLimit(model: d.model, tokens: d.contextTokens)
        }
        return l
    }

    private static func own(sessionId: String, details d: SessionDetails, now: Date, dir: URL) -> Limits? {
        let url = dir.appendingPathComponent("\(sessionId).json")
        let mine = ClaudeAccount.owns(url)   // plan usage from another account (before you switched) doesn't count
        guard let reply = d.lastReply,
              let saved = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
              saved > reply.addingTimeInterval(-10),   // else left over from before the session moved elsewhere
              let data = try? Data(contentsOf: url),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var l = Limits()
        if let w = o["context_window"] as? [String: Any], !(w["current_usage"] is NSNull),
           let id = (o["model"] as? [String: Any])?["id"] as? String,
           SessionDetails.baseModel(id) == SessionDetails.baseModel(d.model) {
            l.contextLimit = (w["context_window_size"] as? Int).flatMap { $0 > 0 ? $0 : nil }
        }
        // Replies bring new numbers, so they must be saved after the latest one. The file is also rewritten
        // without new numbers, so their age counts from that reply.
        if mine, saved >= reply, now.timeIntervalSince(reply) <= freshFor, let rl = o["rate_limits"] as? [String: Any] {
            func window(_ key: String) -> (Double, Double)? {
                guard let w = rl[key] as? [String: Any], let used = (w["used_percentage"] as? NSNumber)?.doubleValue,
                      let reset = (w["resets_at"] as? NSNumber)?.doubleValue, reset > now.timeIntervalSince1970 else { return nil }
                return (used, reset)
            }
            if let (used, reset) = window("five_hour") { l.fiveHour = used; l.fiveReset = reset }
            if let (used, reset) = window("seven_day") { l.week = used; l.weekReset = reset }
        }
        return l
    }
}

enum DetailsRenderer {
    private static let labelFont = NSFont.systemFont(ofSize: 9, weight: .semibold)
    private static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)

    static func draw(_ c: CGContext, bounds: CGRect, details d: SessionDetails?, limits l: Limits?) {
        var x = bounds.minX + 54
        guard let d, d != SessionDetails() else {
            text("No details for this session yet", NSFont.systemFont(ofSize: 12), .init(white: 1, alpha: 0.6),
                 at: NSPoint(x: x, y: bounds.midY - 8))
            return
        }
        var first = true
        func chip(_ label: String, _ value: String, gauge pct: Double? = nil, gaugeWidth: CGFloat = 32,
                  joined: Bool = false, maxWidth: CGFloat = .greatestFiniteMagnitude) {
            let room = min(maxWidth, bounds.maxX - 4 - x - (first ? 0 : joined ? 14 : 17))
            guard room > (pct == nil ? 24 : gaugeWidth + 6 + width(value, valueFont)) else { return }
            if joined && !first {   // same group as the previous one: no divider
                x += 14
            } else if !first {
                c.setFillColor(CGColor(gray: 1, alpha: 0.15))
                c.fill(CGRect(x: x + 8, y: bounds.minY + 5, width: 1, height: bounds.height - 10))
                x += 17
            }
            first = false
            let vx = x + (pct == nil ? 0 : gaugeWidth + 6)
            text(label, labelFont, NSColor(white: 1, alpha: 0.45), at: NSPoint(x: x, y: bounds.minY + 1), maxWidth: room)
            if let pct { gauge(c, x: x, y: bounds.minY + 18, pct: pct, width: gaugeWidth) }
            text(value, valueFont, .white, at: NSPoint(x: vx, y: bounds.minY + 13), maxWidth: room - (vx - x))
            x += min(room, ceil(max(width(label, labelFont), vx - x + width(value, valueFont))))
        }

        if !d.model.isEmpty { chip(d.effort.isEmpty ? "MODEL" : "MODEL · \(d.effort.uppercased())", d.modelName, maxWidth: 110) }
        if d.contextTokens > 0 {
            if let limit = l?.contextLimit {
                chip("CONTEXT", "\(compactTokens(d.contextTokens))/\(compactTokens(limit))",
                     gauge: Double(d.contextTokens) / Double(limit))
            } else {
                chip("CONTEXT", compactTokens(d.contextTokens))
            }
        }
        // Plan limits: one group, each a progress bar with its label and reset time on top.
        func limit(_ name: String, _ used: Double, _ reset: Double, joined: Bool) {
            let label = "\(name) ↻\(resetIn(reset))", value = "\(Int(used.rounded()))%"
            let bar = max(44, ceil(width(label, labelFont) - width(value, valueFont)) - 6)
            chip(label, value, gauge: used / 100, gaugeWidth: bar, joined: joined)
        }
        if let used = l?.fiveHour, let reset = l?.fiveReset { limit("5 HOURS", used, reset, joined: false) }
        if let used = l?.week, let reset = l?.weekReset { limit("WEEK", used, reset, joined: l?.fiveHour != nil) }
        if !d.project.isEmpty { chip("PROJECT", d.project + (d.branch.isEmpty ? "" : " (\(d.branch))")) }
    }

    static func width(_ s: String, _ f: NSFont) -> CGFloat {
        NSAttributedString(string: s, attributes: [.font: f]).size().width
    }

    static func resetIn(_ epoch: Double) -> String {
        let m = Int(max(0, epoch - Date().timeIntervalSince1970) / 60)
        if m >= 24 * 60 { return "\(m / 1440)d\(m % 1440 / 60)h" }
        return m >= 60 ? "\(m / 60)h\(m % 60)m" : "\(m)m"
    }

    static func gauge(_ c: CGContext, x: CGFloat, y: CGFloat, pct: Double, width w: CGFloat = 32) {
        let h: CGFloat = 6
        c.setFillColor(CGColor(gray: 1, alpha: 0.18))
        c.fill(CGRect(x: x, y: y, width: w, height: h))
        let p = min(1, max(0, pct))
        let color: CGColor = p < 0.6 ? CGColor(srgbRed: 0.55, green: 0.82, blue: 0.49, alpha: 1)
            : p < 0.85 ? CGColor(srgbRed: 0.95, green: 0.76, blue: 0.31, alpha: 1)
            : CGColor(srgbRed: 0.91, green: 0.40, blue: 0.36, alpha: 1)
        c.setFillColor(color)
        c.fill(CGRect(x: x, y: y, width: max(1, w * CGFloat(p)), height: h))
    }

    static func text(_ s: String, _ f: NSFont, _ col: NSColor, at p: NSPoint, maxWidth: CGFloat = .greatestFiniteMagnitude) {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let a = NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: col, .paragraphStyle: para])
        if maxWidth < .greatestFiniteMagnitude {
            a.draw(with: NSRect(x: p.x, y: p.y, width: maxWidth, height: f.pointSize + 5), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        } else {
            a.draw(at: p)
        }
    }
}
