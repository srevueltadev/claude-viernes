import Cocoa

// MARK: - The Claude desktop app's own files (read only)
//
// ~/Library/Application Support/Claude/claude-code-sessions/<account>/<org>/local_<id>.json
//   one record per chat in the Code tab: its title, model and the Claude Code session id it runs.
// ~/Library/Application Support/Claude/plan-usage-history.json
//   plan usage the app saw ({"samples": [{"t": ms, "u": {"fh": 5-hour %, "sd": weekly %}}]}).
// claude://code/continue?session=local_<id> opens that chat in the app.

enum DesktopApp {
    struct Chat { var localId: String; var title: String; var model: String; var archived: Bool }

    static let support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Claude")
    private static var byCli: [String: Chat] = [:]
    private static var parsed: [String: (Date, [String], Chat)] = [:]   // file -> (mtime, cli ids, chat)
    private static var lastScan = -1e9

    /// The desktop chat running this Claude Code session, if it is one.
    static func chat(forCli id: String) -> Chat? {
        scanIfNeeded()
        return byCli[id]
    }

    private static func scanIfNeeded() {
        let now = CACurrentMediaTime()
        guard now - lastScan > 3 else { return }
        lastScan = now
        let fm = FileManager.default
        let root = support.appendingPathComponent("claude-code-sessions")
        var seen = Set<String>()
        for a in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
            for o in (try? fm.contentsOfDirectory(atPath: root.appendingPathComponent(a).path)) ?? [] {
                let dir = root.appendingPathComponent(a).appendingPathComponent(o)
                for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasPrefix("local_") && f.hasSuffix(".json") {
                    let path = dir.appendingPathComponent(f).path
                    seen.insert(path)
                    guard let m = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { continue }
                    if let p = parsed[path], p.0 == m { continue }
                    guard let data = fm.contents(atPath: path),
                          let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let local = j["sessionId"] as? String else { continue }
                    let ids = ["cliSessionId", "lastAssistantCliSessionId"].compactMap { j[$0] as? String }.filter { !$0.isEmpty }
                    let chat = Chat(localId: local, title: j["title"] as? String ?? "",
                                    model: j["model"] as? String ?? "", archived: j["isArchived"] as? Bool ?? false)
                    parsed[path] = (m, ids, chat)
                }
            }
        }
        parsed = parsed.filter { seen.contains($0.key) }
        var map: [String: Chat] = [:]
        for (_, ids, chat) in parsed.values { for id in ids { map[id] = chat } }
        byCli = map
    }

    /// Opens that chat in the Claude app.
    static func open(_ chat: Chat) {
        guard let url = URL(string: "claude://code/continue?session=\(chat.localId)") else { return }
        NSWorkspace.shared.open(url)
    }

    /// The newest plan usage sample the Claude app saved (it saves one at most every few minutes,
    /// whenever it checks your usage). No reset times are stored there.
    static func planUsage() -> AccountUsage? {
        let url = support.appendingPathComponent("plan-usage-history.json")
        guard let data = try? Data(contentsOf: url),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let samples = j["samples"] as? [[String: Any]], let last = samples.last,
              let t = (last["t"] as? NSNumber)?.doubleValue, let u = last["u"] as? [String: Any] else { return nil }
        var a = AccountUsage(at: Date(timeIntervalSince1970: t / 1000))
        // No reset times here, so a sample older than its own window is certainly out of date: drop it.
        let age = Date().timeIntervalSince(a.at)
        if age < 5 * 3600 { a.fiveHour = (u["fh"] as? NSNumber)?.doubleValue }
        if age < 7 * 86400 { a.week = (u["sd"] as? NSNumber)?.doubleValue }
        a.fromDesktop = true
        return (a.fiveHour == nil && a.week == nil) ? nil : a
    }

    /// Context window when no status line reported one. Override with
    /// `defaults write com.touchbarclaude.app contextLimit -int 1000000`.
    static func defaultContextLimit(model: String, tokens: Int) -> Int {
        let set = UserDefaults.standard.integer(forKey: "contextLimit")
        if set > 0 { return max(set, tokens) }
        let base = model.lowercased()
        let guess = base.contains("haiku") && !base.contains("[1m]") ? 200_000 : 1_000_000
        return tokens > guess ? 1_000_000 : guess
    }
}

// MARK: - Yes / No at the right of the status page while Claude asks for permission

enum QuickGauges {
    static let width: CGFloat = 92
    static func color(_ pct: Double) -> NSColor {
        pct >= 0.9 ? NSColor(srgbRed: 1, green: 0.36, blue: 0.33, alpha: 1)
            : pct >= 0.7 ? NSColor(srgbRed: 1, green: 0.78, blue: 0.27, alpha: 1)
            : NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)   // Claude clay
    }

    /// While Claude asks for permission: "Yes" (Return) and "No" (Esc) in the gauges' place.
    static func drawAnswerButtons(_ c: CGContext, bounds: CGRect) {
        let x = bounds.maxX - width
        let w = (width - 4) / 2, h = bounds.height - 4
        let font = NSFont.systemFont(ofSize: 12, weight: .bold)
        for (i, (label, color)) in [("✓ Yes", NSColor(srgbRed: 0.30, green: 0.68, blue: 0.36, alpha: 1)),
                                    ("✕ No", NSColor(srgbRed: 0.80, green: 0.30, blue: 0.27, alpha: 1))].enumerated() {
            let r = CGRect(x: x + CGFloat(i) * (w + 4), y: bounds.minY + 2, width: w, height: h)
            color.setFill()
            NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
            let s = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: NSColor.white])
            let sz = s.size()
            s.draw(at: NSPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2))
        }
    }
}

// MARK: - While Claude works: its task list and ⏹ Stop, at the right of the status page

enum WorkControls {
    static let stopWidth: CGFloat = 38
    static let gap: CGFloat = 8
    /// The task block: narrower on the 13" Touch Bar.
    static func taskWidth(_ bounds: CGRect) -> CGFloat { bounds.width < 500 ? 118 : 150 }

    /// Room they take from the right of the page.
    static func width(_ bounds: CGRect, tasks: Bool) -> CGFloat {
        stopWidth + (tasks ? gap + taskWidth(bounds) : 0)
    }

    static func stopRect(_ bounds: CGRect) -> CGRect {
        CGRect(x: bounds.maxX - stopWidth, y: bounds.minY + 2, width: stopWidth, height: bounds.height - 4)
    }

    private static let labelFont = NSFont.systemFont(ofSize: 9, weight: .semibold)
    private static let taskFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    private static let armedFont = NSFont.systemFont(ofSize: 11, weight: .bold)
    private static let green = CGColor(srgbRed: 0.55, green: 0.82, blue: 0.49, alpha: 1)

    /// `armed`: tapped once, a second tap stops Claude (a brush against the Touch Bar shouldn't).
    static func draw(_ c: CGContext, bounds: CGRect, progress: (done: Int, total: Int, current: String)?, armed: Bool) {
        // ⏹ Stop
        let r = stopRect(bounds)
        if armed {
            NSColor(srgbRed: 0.80, green: 0.30, blue: 0.27, alpha: 1).setFill()
            NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
            let s = NSAttributedString(string: "Stop?", attributes: [.font: armedFont, .foregroundColor: NSColor.white])
            let sz = s.size()
            s.draw(at: NSPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2))
        } else {
            NSColor(white: 1, alpha: 0.16).setFill()
            NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
            NSColor(srgbRed: 0.91, green: 0.40, blue: 0.36, alpha: 1).setFill()
            NSBezierPath(roundedRect: CGRect(x: r.midX - 5.5, y: r.midY - 5.5, width: 11, height: 11), xRadius: 2, yRadius: 2).fill()
        }

        // Tasks: "TASKS 2/5" over a progress bar and what Claude is on now.
        guard let p = progress else { return }
        let w = taskWidth(bounds)
        let x = r.minX - gap - w
        DetailsRenderer.text("TASKS \(p.done)/\(p.total)", labelFont, NSColor(white: 1, alpha: 0.45),
                             at: NSPoint(x: x, y: bounds.minY + 1), maxWidth: w)
        let bar: CGFloat = 26
        c.setFillColor(CGColor(gray: 1, alpha: 0.18))
        c.fill(CGRect(x: x, y: bounds.minY + 18, width: bar, height: 6))
        c.setFillColor(green)
        let frac = p.total > 0 ? CGFloat(p.done) / CGFloat(p.total) : 0
        c.fill(CGRect(x: x, y: bounds.minY + 18, width: max(1, bar * frac), height: 6))
        DetailsRenderer.text(p.current, taskFont, NSColor(white: 1, alpha: 0.9),
                             at: NSPoint(x: x + bar + 6, y: bounds.minY + 13), maxWidth: w - bar - 6)
    }
}

// MARK: - /compact at the right of the status page, once the context is nearly full

enum CompactButton {
    static let width: CGFloat = 108

    static func rect(_ bounds: CGRect) -> CGRect {
        CGRect(x: bounds.maxX - width, y: bounds.minY + 2, width: width, height: bounds.height - 4)
    }

    static func draw(_ c: CGContext, bounds: CGRect, pct: Double) {
        let r = rect(bounds)
        NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 0.35).setFill()
        NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let s = NSMutableAttributedString(string: "/compact ", attributes: [.font: font, .foregroundColor: NSColor.white])
        s.append(NSAttributedString(string: "\(Int(pct.rounded()))%", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold), .foregroundColor: QuickGauges.color(pct / 100)]))
        let sz = s.size()
        s.draw(at: NSPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2))
    }
}
