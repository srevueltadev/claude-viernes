import Cocoa

/// Checks GitHub for a newer Claude Viernes and updates on request. On a Mac, Claude Viernes is built from a git
/// checkout (the folder install.sh ran in, which build.sh records in Info.plist), so an update is
/// `git pull` + `./install.sh`: the same as updating by hand. Only fast-forwards count, so a checkout with
/// your own commits on it is never offered an update it can't apply cleanly.
final class Updater {
    enum State: Equatable { case unknown, upToDate, available(behind: Int), failed(String) }

    /// The checkout this copy was built from.
    let source: String?
    private(set) var state = State.unknown
    private(set) var busy = false
    var onChange: (() -> Void)?
    private var timer: Timer?

    init(source: String? = Bundle.main.object(forInfoDictionaryKey: "ClaudeViernesSource") as? String) {
        self.source = source
    }

    var automatic: Bool {
        get { UserDefaults.standard.object(forKey: "checkForUpdates") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "checkForUpdates") }
    }

    var available: Bool { if case .available = state { return true } else { return false } }

    /// The commit this copy was built from, for the menu.
    var version: String { Bundle.main.object(forInfoDictionaryKey: "ClaudeViernesCommit") as? String ?? "" }

    /// Checks a minute after launch, then whenever a day has passed (looked at every few hours).
    func start() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.checkIfDue() }
        timer = Timer.scheduledTimer(withTimeInterval: 3 * 3600, repeats: true) { [weak self] _ in self?.checkIfDue() }
    }

    private func checkIfDue() {
        let last = UserDefaults.standard.double(forKey: "lastUpdateCheck")
        guard automatic, Date().timeIntervalSince1970 - last > 24 * 3600 else { return }
        check()
    }

    func check(done: ((State) -> Void)? = nil) {
        guard !busy else { return }
        guard let source, FileManager.default.fileExists(atPath: source + "/.git") else {
            state = .failed("This copy wasn't built from a git checkout, so it can't update itself. Download the latest version from GitHub.")
            done?(state); onChange?()
            return
        }
        busy = true
        DispatchQueue.global(qos: .utility).async { [self] in
            let s = Self.compare(source)
            DispatchQueue.main.async {
                self.busy = false
                self.state = s
                if case .failed = s {} else { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheck") }
                done?(s)
                self.onChange?()
            }
        }
    }

    /// Fetches the branch this checkout follows and counts the commits it's behind (fast-forward only).
    static func compare(_ dir: String) -> State {
        guard git(dir, "fetch", "--quiet").ok else { return .failed("Couldn't reach GitHub.") }
        guard git(dir, "rev-parse", "--abbrev-ref", "@{u}").ok else { return .failed("This checkout doesn't follow a branch on GitHub.") }
        let behind = Int(git(dir, "rev-list", "--count", "HEAD..@{u}").out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        guard behind > 0 else { return .upToDate }
        return git(dir, "merge-base", "--is-ancestor", "HEAD", "@{u}").ok ? .available(behind: behind) : .upToDate
    }

    /// Pulls and reinstalls. install.sh restarts Claude Viernes, so on success this app is replaced.
    func update(failed: @escaping (String) -> Void) {
        guard let source else { return }
        let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/claudebar/update.log").path
        let login = FileManager.default.fileExists(atPath: NSHomeDirectory() + "/Library/LaunchAgents/com.touchbarclaude.app.plist")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "{ cd \"$1\" && git pull --ff-only && ./install.sh $2; } > \"$3\" 2>&1",
                       "update", source, login ? "--login" : "", log]
        p.environment = ProcessInfo.processInfo.environment.merging(["GIT_TERMINAL_PROMPT": "0"]) { $1 }
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { proc in
            guard proc.terminationStatus != 0 else { return }
            let tail = (try? String(contentsOfFile: log, encoding: .utf8))?.split(separator: "\n").suffix(6).joined(separator: "\n") ?? ""
            DispatchQueue.main.async { failed(tail.isEmpty ? "git pull didn't work: the checkout may have changes of its own." : tail) }
        }
        busy = true
        onChange?()
        do { try p.run() } catch { busy = false; failed(error.localizedDescription) }
    }

    @discardableResult
    static func git(_ dir: String, _ args: String...) -> (ok: Bool, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir] + args
        p.environment = ProcessInfo.processInfo.environment.merging(["GIT_TERMINAL_PROMPT": "0"]) { $1 }
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return (false, "") }
        // Never hang on a slow network: give up after a minute.
        let deadline = DispatchTime.now() + 60
        DispatchQueue.global().asyncAfter(deadline: deadline) { if p.isRunning { p.terminate() } }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus == 0, String(decoding: data, as: UTF8.self))
    }
}
