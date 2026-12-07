import Cocoa

// MARK: - The sessions page: one button per open Claude Code session; tap to jump to it

struct SessionChip: Equatable {
    enum State { case waiting, working, done, idle }
    var id: String
    var name: String      // project (branch), or the chat's title in the Claude app
    var state: State
    var workStart: Double
}

extension StatusModel {
    /// Every open session, those that need you first, then at work, then done, then the newest.
    func sessionChips() -> [SessionChip] {
        let now = Date().timeIntervalSince1970
        let rank: [SessionChip.State: Int] = [.waiting: 0, .working: 1, .done: 2, .idle: 3]
        return sessions.map { s -> (SessionChip, Double) in
            let state: SessionChip.State
            switch s.state {
            case "waiting": state = .waiting
            case "working": state = now - s.updated < Self.staleWorking ? .working : .idle
            case "done": state = now - s.since < Self.doneHold ? .done : .idle
            default: state = .idle
            }
            let lines = meta(s.id)
            var name = lines.count > 4 && !lines[4].isEmpty ? lines[4] : lines.count > 1 ? (lines[1] as NSString).lastPathComponent : ""
            if lines.count > 5, !lines[5].isEmpty { name += " (\(lines[5]))" }
            if let chat = DesktopApp.chat(forCli: s.id), !chat.title.isEmpty { name = chat.title }
            if name.isEmpty { name = "Session" }
            return (SessionChip(id: s.id, name: name, state: state, workStart: s.workStart), s.updated)
        }
        .sorted { a, b in rank[a.0.state]! != rank[b.0.state]! ? rank[a.0.state]! < rank[b.0.state]! : a.1 > b.1 }
        .map(\.0)
    }
}

/// A button on the sessions page: a session, or ✓ / ✕ right after one that asks for permission.
enum SessionRow: Equatable {
    case session(SessionChip)
    case answer(sessionId: String, approve: Bool)
    case close(sessionId: String)
    /// × tapped: "Close <name>?", then Close / Cancel, in place of that session.
    case confirmText(SessionChip)
    case confirm(sessionId: String, close: Bool)
}

final class SessionsPage: NSView, NSScrubberDataSource, NSScrubberFlowLayoutDelegate {
    private let scrubber = NSScrubber()
    private let empty = NSTextField(labelWithString: "No Claude Code sessions open")
    private(set) var chips: [SessionChip] = []
    private var rows: [SessionRow] = []
    var onPick: ((SessionChip) -> Void)?
    /// ✓ / ✕ tapped for one session: (session, approve).
    var onAnswer: ((String, Bool) -> Void)?
    /// Close confirmed on the bar: close that session.
    var onClose: ((SessionChip) -> Void)?
    /// The session whose × was tapped: it asks right there, for a few seconds.
    private var confirming: String?
    private var confirmToken = 0
    private static let itemId = NSUserInterfaceItemIdentifier("session")
    private var lastMinute = -1

    override init(frame: NSRect) {
        super.init(frame: frame)
        scrubber.translatesAutoresizingMaskIntoConstraints = false
        scrubber.dataSource = self
        scrubber.delegate = self
        scrubber.mode = .free
        scrubber.isContinuous = false
        scrubber.selectionBackgroundStyle = .roundedBackground
        scrubber.showsAdditionalContentIndicators = true
        let layout = NSScrubberFlowLayout()
        layout.itemSpacing = 6
        scrubber.scrubberLayout = layout
        scrubber.register(SessionItemView.self, forItemIdentifier: Self.itemId)
        addSubview(scrubber)
        empty.translatesAutoresizingMaskIntoConstraints = false
        empty.font = .systemFont(ofSize: 13)
        empty.textColor = NSColor(white: 1, alpha: 0.6)
        empty.isHidden = true
        addSubview(empty)
        NSLayoutConstraint.activate([
            scrubber.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrubber.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrubber.topAnchor.constraint(equalTo: topAnchor),
            scrubber.bottomAnchor.constraint(equalTo: bottomAnchor),
            empty.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            empty.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Refreshed about once a second while the page is up: states change, and working times tick.
    func setChips(_ list: [SessionChip]) {
        let minute = Int(Date().timeIntervalSince1970 / 60)
        guard list != chips || minute != lastMinute else { return }
        lastMinute = minute
        chips = list
        rebuild()
    }

    private func rebuild() {
        if let c = confirming, !chips.contains(where: { $0.id == c }) { confirming = nil }
        // Each session that asks gets its own Yes / No, so several can be answered from here;
        // and every session a × to close it, which asks right there first.
        rows = chips.flatMap { c -> [SessionRow] in
            if c.id == confirming {
                return [.confirmText(c), .confirm(sessionId: c.id, close: true), .confirm(sessionId: c.id, close: false)]
            }
            return (c.state == .waiting ? [.session(c), .answer(sessionId: c.id, approve: true), .answer(sessionId: c.id, approve: false)]
                : [.session(c)]) + [.close(sessionId: c.id)]
        }
        empty.isHidden = !chips.isEmpty
        scrubber.reloadData()
    }

    private func setConfirming(_ sid: String?) {
        confirming = sid
        confirmToken += 1
        let token = confirmToken
        rebuild()
        guard sid != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in   // no answer: never mind
            guard let self, self.confirmToken == token else { return }
            self.setConfirming(nil)
        }
    }

    func numberOfItems(for scrubber: NSScrubber) -> Int { rows.count }

    func scrubber(_ scrubber: NSScrubber, viewForItemAt index: Int) -> NSScrubberItemView {
        let v = scrubber.makeItem(withIdentifier: Self.itemId, owner: nil) as? SessionItemView ?? SessionItemView()
        v.row = rows[index]
        return v
    }

    func scrubber(_ scrubber: NSScrubber, layout: NSScrubberFlowLayout, sizeForItemAt index: Int) -> NSSize {
        switch rows[index] {
        case .session(let c): return NSSize(width: ceil(SessionItemView.width(of: c)), height: 30)
        case .answer(_, let approve): return NSSize(width: approve ? 58 : 50, height: 30)
        case .close: return NSSize(width: 26, height: 30)
        case .confirmText(let c): return NSSize(width: ceil(SessionItemView.confirmText(c).size().width) + 16, height: 30)
        case .confirm(_, let close): return NSSize(width: close ? 64 : 70, height: 30)
        }
    }

    func scrubber(_ scrubber: NSScrubber, didSelectItemAt index: Int) {
        guard rows.indices.contains(index) else { return }
        switch rows[index] {
        case .session(let c): onPick?(c)
        case .answer(let sid, let approve): onAnswer?(sid, approve)
        case .close(let sid): setConfirming(sid)
        case .confirmText: break
        case .confirm(let sid, let close):
            setConfirming(nil)
            if close, let c = chips.first(where: { $0.id == sid }) { onClose?(c) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { scrubber.selectedIndex = -1 }
    }
}

final class SessionItemView: NSScrubberItemView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }   // clickable in the island
    var row: SessionRow? { didSet { needsDisplay = true } }
    private static let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    private static let padding: CGFloat = 10, dot: CGFloat = 8

    /// "!" needs you, the working time, "✓" done; nothing when idle.
    private static func badge(_ c: SessionChip) -> String {
        switch c.state {
        case .waiting: return "!"
        case .done: return "✓"
        case .idle: return ""
        case .working:
            let s = Int(max(0, Date().timeIntervalSince1970 - c.workStart))
            return s < 60 ? "<1m" : s < 3600 ? "\(s / 60)m" : "\(s / 3600)h"
        }
    }

    private static func text(_ c: SessionChip) -> NSAttributedString {
        let s = NSMutableAttributedString(string: String(c.name.prefix(28)) + (c.name.count > 28 ? "…" : ""),
                                          attributes: [.font: font, .foregroundColor: NSColor.white])
        let b = badge(c)
        if !b.isEmpty {
            s.append(NSAttributedString(string: "  " + b, attributes: [.font: timeFont, .foregroundColor: NSColor(white: 1, alpha: 0.55)]))
        }
        return s
    }

    /// "Close claude-viernes (main)?"
    static func confirmText(_ c: SessionChip) -> NSAttributedString {
        let s = NSMutableAttributedString(string: "Close ", attributes: [.font: font, .foregroundColor: NSColor(white: 1, alpha: 0.7)])
        s.append(NSAttributedString(string: String(c.name.prefix(28)), attributes: [.font: font, .foregroundColor: NSColor.white]))
        s.append(NSAttributedString(string: "?", attributes: [.font: font, .foregroundColor: NSColor(white: 1, alpha: 0.7)]))
        return s
    }

    static func width(of c: SessionChip) -> CGFloat {
        padding + dot + 6 + text(c).size().width + padding
    }

    static func color(_ s: SessionChip.State) -> NSColor {
        switch s {
        case .waiting: return NSColor(srgbRed: 1, green: 0.62, blue: 0.2, alpha: 1)       // amber
        case .working: return NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)   // Claude clay
        case .done: return NSColor(srgbRed: 0.45, green: 0.85, blue: 0.5, alpha: 1)       // green
        case .idle: return NSColor(white: 1, alpha: 0.35)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let row else { return }
        let c: SessionChip
        switch row {
        case .session(let chip): c = chip
        case .answer(_, let approve):
            (approve ? NSColor(srgbRed: 0.30, green: 0.68, blue: 0.36, alpha: 1) : NSColor(srgbRed: 0.80, green: 0.30, blue: 0.27, alpha: 1)).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
            let s = NSAttributedString(string: approve ? "✓ Yes" : "✕ No",
                                       attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .bold), .foregroundColor: NSColor.white])
            let sz = s.size()
            s.draw(at: NSPoint(x: bounds.midX - sz.width / 2, y: bounds.midY - sz.height / 2))
            return
        case .confirmText(let chip):
            let s = Self.confirmText(chip)
            let sz = s.size()
            s.draw(at: NSPoint(x: 8, y: bounds.midY - sz.height / 2))
            return
        case .confirm(_, let close):
            (close ? NSColor(srgbRed: 0.80, green: 0.30, blue: 0.27, alpha: 1) : NSColor(white: 1, alpha: 0.18)).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
            let s = NSAttributedString(string: close ? "Close" : "Cancel",
                                       attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white])
            let sz = s.size()
            s.draw(at: NSPoint(x: bounds.midX - sz.width / 2, y: bounds.midY - sz.height / 2))
            return
        case .close:
            // A quiet ×, tucked against its session: closing asks first.
            let s = NSAttributedString(string: "×", attributes: [.font: NSFont.systemFont(ofSize: 17, weight: .medium),
                                                                 .foregroundColor: NSColor(white: 1, alpha: 0.5)])
            let sz = s.size()
            s.draw(at: NSPoint(x: bounds.midX - sz.width / 2, y: bounds.midY - sz.height / 2))
            return
        }
        (c.state == .waiting ? NSColor(srgbRed: 1, green: 0.62, blue: 0.2, alpha: 0.28) : NSColor(white: 1, alpha: 0.14)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        Self.color(c.state).setFill()
        NSBezierPath(ovalIn: NSRect(x: Self.padding, y: bounds.midY - Self.dot / 2, width: Self.dot, height: Self.dot)).fill()
        let s = Self.text(c)
        let sz = s.size()
        s.draw(at: NSPoint(x: Self.padding + Self.dot + 6, y: bounds.midY - sz.height / 2))
    }
}

// MARK: - Opening the file Claude works on

enum EditorOpener {
    /// Editors, in the order we'd pick a running one: VS Code, Cursor, Insiders, Windsurf, Zed, Sublime, Xcode.
    static let editors = ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.microsoft.VSCodeInsiders",
                          "com.exafunction.windsurf", "dev.zed.Zed", "com.sublimetext.4", "com.apple.dt.Xcode"]

    /// Opens the file in: the editor you set (`defaults write com.touchbarclaude.app editor <bundle id>`),
    /// else the editor running Claude, else an editor that's open, else the file's default app.
    static func open(_ path: String, hostBundleId: String?) {
        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) else { NSSound.beep(); return }
        let url = URL(fileURLWithPath: path)
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let choice = [UserDefaults.standard.string(forKey: "editor"), hostBundleId.flatMap { editors.contains($0) ? $0 : nil }]
            .compactMap { $0 }.first ?? editors.first { running.contains($0) }
        if let id = choice, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: cfg)
        } else {
            NSWorkspace.shared.open(url)
        }
    }
}
