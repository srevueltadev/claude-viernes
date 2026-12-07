import Cocoa

// MARK: - Slash commands (the Touch Bar's "/" page)

struct SlashCommand: Equatable {
    /// reply: a quick reply (`name` is the message). mode: the permission mode button (`name` is the mode).
    /// copy: copy Claude's last reply ("reply") or code block ("code"). model: /model <name>.
    enum Kind { case builtin, project, user, plugin, reply, mode, copy, model }
    let name: String      // without the leading "/", e.g. "compact" or "postman:api-testing"
    let kind: Kind
    var recent = false    // one you used lately: shown first
    var current = false   // model buttons: the session's model now
}

enum CommandCatalog {
    static let desktopBundleId = "com.anthropic.claudefordesktop"

    /// Claude Code's own commands, most useful first. `true`: only in a terminal (they open
    /// terminal dialogs the Claude app doesn't have), so they're left out for desktop sessions.
    private static let builtins: [(name: String, terminalOnly: Bool)] = [
        ("compact", false), ("clear", false), ("context", false), ("usage", false), ("model", false),
        ("rewind", false), ("resume", true), ("code-review", false),
        // (the project's and your own commands go here)
        ("simplify", false), ("security-review", false), ("init", false), ("memory", false),
        ("export", false), ("status", false), ("loop", false), ("schedule", false),
        ("fewer-permission-prompts", false), ("agents", false), ("mcp", false), ("plugin", false),
        ("help", false), ("cost", false), ("review", false), ("pr-comments", false), ("add-dir", false),
        ("todos", false), ("fast", false), ("output-style", false), ("release-notes", false), ("feedback", false),
        ("artifacts", false), ("ide", true), ("vim", true), ("theme", true), ("login", true), ("logout", true),
        ("upgrade", true), ("privacy-settings", true), ("install-github-app", true), ("sandbox", true),
        ("doctor", true), ("config", true), ("permissions", true), ("hooks", true),
        ("statusline", true), ("terminal-setup", true), ("exit", true),
    ]
    private static let coreCount = 8

    /// Everything you can type after "/" in this session: built-ins, the project's commands and
    /// skills (listed by the hook), yours in ~/.claude, then enabled plugins' skills.
    static func load(desktop: Bool, projectCommands: [String]) -> [SlashCommand] {
        var out: [SlashCommand] = []
        var seen = Set<String>()
        func add(_ name: String, _ kind: SlashCommand.Kind) {
            let n = String(name.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || "-_:.".unicodeScalars.contains($0) })
            guard !n.isEmpty, seen.insert(n).inserted else { return }
            out.append(SlashCommand(name: n, kind: kind))
        }
        let builtins = Self.builtins.filter { !(desktop && $0.terminalOnly) }.map(\.name)
        let core = Array(builtins.prefix(coreCount)), rest = Array(builtins.dropFirst(coreCount))

        core.forEach { add($0, .builtin) }
        projectCommands.forEach { add($0, .project) }
        let claude = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
        markdownNames(in: claude.appendingPathComponent("commands")).forEach { add($0, .user) }
        skillNames(in: claude.appendingPathComponent("skills")).forEach { add($0, .user) }
        rest.forEach { add($0, .builtin) }
        for (plugin, dir) in enabledPlugins(claude) + syncedPlugins(claude) {
            markdownNames(in: dir.appendingPathComponent("commands")).forEach { add("\(plugin):\($0)", .plugin) }
            skillNames(in: dir.appendingPathComponent("skills"), nested: true).forEach { add("\(plugin):\($0)", .plugin) }
        }
        // Skills synced from claude.ai (docs, pdf, xlsx, deep-research...), invoked as anthropic-skills:<name>.
        if let mine = syncedFolder(claude.appendingPathComponent("skills/synced")) {
            skillNames(in: mine).forEach { add("anthropic-skills:\($0)", .plugin) }
        }
        // The ones you used lately come first, newest first (only those this session can run).
        var recent: [SlashCommand] = []
        for name in recentNames() {
            guard recent.count < recentCount, let i = out.firstIndex(where: { $0.name == name }) else { continue }
            var cmd = out.remove(at: i)
            cmd.recent = true
            recent.append(cmd)
        }
        return recent + out
    }

    static let recentCount = 5

    /// Slash commands from Claude Code's prompt history (~/.claude/history.jsonl), newest first, each once.
    /// Only the end of the file is read: it holds every prompt ever typed and only grows.
    static func recentNames() -> [String] {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/history.jsonl")
        guard let fh = FileHandle(forReadingAtPath: url.path) else { return [] }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        try? fh.seek(toOffset: size > 256_000 ? size - 256_000 : 0)
        let data = fh.readDataToEndOfFile()
        var names: [String] = [], seen = Set<String>()
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
            guard names.count < 40,
                  let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let text = o["display"] as? String, text.hasPrefix("/"), text.count > 1 else { continue }
            let name = String(text.dropFirst().prefix { !$0.isWhitespace })
            if seen.insert(name).inserted { names.append(name) }
        }
        return names
    }

    private static func markdownNames(in dir: URL) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return files.filter { $0.hasSuffix(".md") }.map { String($0.dropLast(3)) }.sorted()
    }

    /// Skill folders with a SKILL.md, by their `name:` (else the folder name). Skips skills marked
    /// `user-invocable: false` and the "synced" folder (claude.ai skills the app manages itself).
    /// `nested`: plugins may group skills in category folders (skills/<group>/<skill>/SKILL.md).
    private static func skillNames(in dir: URL, nested: Bool = false) -> [String] {
        let fm = FileManager.default
        let folders = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0 != "synced" && !$0.hasPrefix(".") }
        return folders.flatMap { f -> [String] in
            let sub = dir.appendingPathComponent(f), skill = sub.appendingPathComponent("SKILL.md")
            guard fm.fileExists(atPath: skill.path) else { return nested ? skillNames(in: sub) : [] }
            let meta = frontmatter(skill)
            if meta["user-invocable"]?.lowercased() == "false" { return [] }
            return [meta["name"].flatMap { $0.isEmpty ? nil : $0 } ?? f]
        }.sorted()
    }

    /// claude.ai syncs plugins and skills per account into "<org>_<account>" folders. Only the logged-in
    /// account's folder counts, so after switching accounts you see that account's commands.
    private static func syncedFolder(_ root: URL) -> URL? {
        let folders = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { !$0.hasPrefix(".") }
        guard let account = ClaudeAccount.current() else { return nil }
        return folders.first { $0.hasSuffix("_\(account.uuid)") }.map { root.appendingPathComponent($0) }
    }

    /// Plugins synced from claude.ai for the logged-in account (each is a folder next to manifest.json).
    private static func syncedPlugins(_ claude: URL) -> [(String, URL)] {
        guard let dir = syncedFolder(claude.appendingPathComponent("plugins/synced")) else { return [] }
        var isDir: ObjCBool = false
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted().compactMap { f in
            let u = dir.appendingPathComponent(f)
            guard !f.hasPrefix("."), FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue
            else { return nil }
            return (f, u)
        }
    }

    /// The `key: value` lines between the leading `---` markers of a markdown file.
    private static func frontmatter(_ url: URL) -> [String: String] {
        guard let fh = FileHandle(forReadingAtPath: url.path) else { return [:] }
        defer { try? fh.close() }
        guard let s = String(data: fh.readData(ofLength: 4096), encoding: .utf8), s.hasPrefix("---") else { return [:] }
        var out: [String: String] = [:]
        for line in s.split(separator: "\n").dropFirst() {
            if line.hasPrefix("---") { break }
            guard !line.hasPrefix(" "), let i = line.firstIndex(of: ":") else { continue }
            let key = line[..<i].trimmingCharacters(in: .whitespaces)
            out[key] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
        return out
    }

    /// Enabled plugins (from ~/.claude/settings.json) and where each is installed.
    private static func enabledPlugins(_ claude: URL) -> [(String, URL)] {
        func json(_ name: String) -> [String: Any] {
            (try? Data(contentsOf: claude.appendingPathComponent(name)))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        }
        let enabled = json("settings.json")["enabledPlugins"] as? [String: Any] ?? [:]
        let installed = (json("plugins/installed_plugins.json")["plugins"] as? [String: Any]) ?? [:]
        return enabled.keys.sorted().compactMap { key in
            guard (enabled[key] as? Bool) == true,
                  let entry = (installed[key] as? [[String: Any]])?.first,
                  let path = entry["installPath"] as? String else { return nil }
            let name = key.split(separator: "@").first.map(String.init) ?? key
            return (name, URL(fileURLWithPath: path))
        }
    }
}

// MARK: - Typing into the app running Claude

enum KeyTyper {
    /// Posting keystrokes needs the Accessibility permission (Privacy & Security → Accessibility).
    static var allowed: Bool { CGPreflightPostEventAccess() }
    /// Shows macOS's own "allow in System Settings" prompt (once; after that it's up to the user).
    static func requestAccess() { _ = CGRequestPostEventAccess() }

    /// Presses one key (36 Return, 53 Escape) in the frontmost app.
    static func press(_ key: CGKeyCode, flags: CGEventFlags = []) {
        DispatchQueue.global(qos: .userInitiated).async {
            let src = CGEventSource(stateID: .hidSystemState)
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down) else { continue }
                e.flags = flags
                e.post(tap: .cghidEventTap)
                usleep(20_000)
            }
        }
    }

        /// Types `text` into the frontmost app, then presses Return if asked.
    static func type(_ text: String, pressReturn: Bool, done: @escaping () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let src = CGEventSource(stateID: .hidSystemState)
            func post(key: CGKeyCode, unit: UniChar?) {
                for down in [true, false] {
                    guard let e = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down) else { continue }
                    e.flags = []
                    if var u = unit { e.keyboardSetUnicodeString(stringLength: 1, unicodeString: &u) }
                    e.post(tap: .cghidEventTap)
                }
            }
            for unit in text.utf16 {
                post(key: 0, unit: unit)
                usleep(8_000)
            }
            if pressReturn {
                usleep(120_000)   // let Claude Code's "/" menu catch up first
                post(key: 36, unit: nil)
            }
            DispatchQueue.main.async(execute: done)
        }
    }
}

// MARK: - The "/" page: a scrollable row of commands

final class CommandsPage: NSView, NSScrubberDataSource, NSScrubberFlowLayoutDelegate {
    private let scrubber = NSScrubber()
    private let toastBox = NSView()
    private let toastLabel = NSTextField(labelWithString: "")
    private var toastToken = 0
    private(set) var commands: [SlashCommand] = []
    var onPick: ((SlashCommand) -> Void)?
    private static let itemId = NSUserInterfaceItemIdentifier("command")

    override init(frame: NSRect) {
        super.init(frame: frame)
        scrubber.translatesAutoresizingMaskIntoConstraints = false
        scrubber.dataSource = self
        scrubber.delegate = self
        scrubber.mode = .free
        scrubber.isContinuous = false              // sliding a finger scrolls; it never picks a command
        scrubber.selectionBackgroundStyle = .roundedBackground
        scrubber.showsAdditionalContentIndicators = true
        let layout = NSScrubberFlowLayout()
        layout.itemSpacing = 6
        scrubber.scrubberLayout = layout
        scrubber.register(CommandItemView.self, forItemIdentifier: Self.itemId)
        addSubview(scrubber)

        toastBox.translatesAutoresizingMaskIntoConstraints = false
        toastBox.wantsLayer = true
        toastBox.layer?.backgroundColor = NSColor.black.cgColor
        toastBox.isHidden = true
        toastLabel.translatesAutoresizingMaskIntoConstraints = false
        toastLabel.font = .systemFont(ofSize: 13, weight: .medium)
        toastLabel.textColor = .white
        toastLabel.alignment = .center
        toastLabel.lineBreakMode = .byTruncatingTail
        toastBox.addSubview(toastLabel)
        addSubview(toastBox)

        NSLayoutConstraint.activate([
            scrubber.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrubber.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrubber.topAnchor.constraint(equalTo: topAnchor),
            scrubber.bottomAnchor.constraint(equalTo: bottomAnchor),
            toastBox.leadingAnchor.constraint(equalTo: leadingAnchor),
            toastBox.trailingAnchor.constraint(equalTo: trailingAnchor),
            toastBox.topAnchor.constraint(equalTo: topAnchor),
            toastBox.bottomAnchor.constraint(equalTo: bottomAnchor),
            toastLabel.leadingAnchor.constraint(equalTo: toastBox.leadingAnchor, constant: 8),
            toastLabel.trailingAnchor.constraint(equalTo: toastBox.trailingAnchor, constant: -8),
            toastLabel.centerYAnchor.constraint(equalTo: toastBox.centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func setCommands(_ list: [SlashCommand]) {
        guard list != commands else { return }
        commands = list
        scrubber.reloadData()
        scrubber.scrollItem(at: 0, to: .leading)
    }

    /// A short message over the row (what was typed, or why it couldn't be).
    func toast(_ message: String, seconds: Double = 2.2) {
        toastToken += 1
        let token = toastToken
        toastLabel.stringValue = message
        toastBox.isHidden = false
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.toastToken == token else { return }
            self.toastBox.isHidden = true
        }
    }

    func numberOfItems(for scrubber: NSScrubber) -> Int { commands.count }

    func scrubber(_ scrubber: NSScrubber, viewForItemAt index: Int) -> NSScrubberItemView {
        let v = scrubber.makeItem(withIdentifier: Self.itemId, owner: nil) as? CommandItemView ?? CommandItemView()
        v.command = commands[index]
        return v
    }

    func scrubber(_ scrubber: NSScrubber, layout: NSScrubberFlowLayout, sizeForItemAt index: Int) -> NSSize {
        NSSize(width: ceil(CommandItemView.width(of: commands[index])), height: 30)
    }

    func scrubber(_ scrubber: NSScrubber, didSelectItemAt index: Int) {
        guard commands.indices.contains(index) else { return }
        onPick?(commands[index])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { scrubber.selectedIndex = -1 }   // so the same one can be tapped again
    }
}

final class CommandItemView: NSScrubberItemView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }   // clickable in the island
    var command: SlashCommand? { didSet { needsDisplay = true } }
    private static let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let padding: CGFloat = 12

    static func width(of c: SlashCommand) -> CGFloat {
        text(c).size().width + padding * 2
    }

    /// "/compact", “continue” for a quick reply, "⇧⇥ Plan" for the mode button.
    private static func text(_ c: SlashCommand) -> NSAttributedString {
        let dim = NSColor(white: 1, alpha: 0.45)
        switch c.kind {
        case .reply:
            return NSAttributedString(string: "“\(c.name)”", attributes: [.font: font, .foregroundColor: color(.reply)])
        case .copy:
            let s = NSMutableAttributedString(string: "⧉ ", attributes: [.font: font, .foregroundColor: dim])
            s.append(NSAttributedString(string: c.name == "code" ? "Copy code" : "Copy reply", attributes: [.font: font, .foregroundColor: NSColor.white]))
            return s
        case .model:
            return NSAttributedString(string: c.name.prefix(1).uppercased() + c.name.dropFirst(),
                                      attributes: [.font: font, .foregroundColor: c.current ? NSColor.black : color(.model)])
        case .mode:
            let s = NSMutableAttributedString(string: "⇧⇥ ", attributes: [.font: font, .foregroundColor: dim])
            s.append(NSAttributedString(string: PermissionMode.label(c.name), attributes: [.font: font, .foregroundColor: color(.mode)]))
            return s
        default:
            let s = NSMutableAttributedString(string: "/", attributes: [.font: font, .foregroundColor: dim])
            s.append(NSAttributedString(string: c.name, attributes: [.font: font, .foregroundColor: color(c.kind)]))
            return s
        }
    }

    private static func color(_ k: SlashCommand.Kind) -> NSColor {
        switch k {
        case .builtin: return .white
        case .project: return NSColor(srgbRed: 0.95, green: 0.76, blue: 0.31, alpha: 1)   // gold
        case .user: return NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)      // Claude clay
        case .plugin: return NSColor(srgbRed: 0.44, green: 0.72, blue: 0.91, alpha: 1)    // sky
        case .reply: return NSColor(srgbRed: 0.55, green: 0.82, blue: 0.49, alpha: 1)     // green
        case .mode: return NSColor(srgbRed: 0.95, green: 0.76, blue: 0.31, alpha: 1)      // gold
        case .copy: return .white
        case .model: return NSColor(srgbRed: 0.44, green: 0.72, blue: 0.91, alpha: 1)     // sky
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let cmd = command else { return }
        let box = bounds.insetBy(dx: 0, dy: 0)
        // Recent ones: a warmer background, so the row reads "your latest, then everything".
        let bg: NSColor = cmd.recent ? NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 0.30)
            : cmd.kind == .reply ? NSColor(srgbRed: 0.55, green: 0.82, blue: 0.49, alpha: 0.18)
            : cmd.kind == .model && cmd.current ? NSColor(srgbRed: 0.44, green: 0.72, blue: 0.91, alpha: 1)
            : NSColor(white: 1, alpha: 0.14)
        bg.setFill()
        NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7).fill()
        let s = Self.text(cmd)
        let sz = s.size()
        s.draw(at: NSPoint(x: box.minX + Self.padding, y: box.midY - sz.height / 2))
    }
}
