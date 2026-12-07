# Claude Viernes

**Claude Viernes** is a free, open-source companion app for **Claude Code** on Mac and Windows. A little Claude guy shows what Claude Code is doing, puts **every slash command one click away**, and keeps your **plan usage** in view.

**On Mac and Windows.** It lives on the Touch Bar, at the top of the screen, or just above the Windows taskbar, and works with Claude Code in Terminal, VS Code and the Claude desktop app.

<img width="1085" alt="Claude Viernes on a real MacBook Touch Bar: the mascot at work, with the Status, / and Stats buttons on the right" src="docs/images/touchbar-status.png" />

| Mac, at the top of the screen | Windows, above the taskbar |
|:---:|:---:|
| <img width="430" alt="Claude Viernes at the top of a Mac screen, open" src="docs/images/island-open.png" /> | <img width="400" alt="Claude Viernes above the Windows taskbar, open" src="docs/images/windows-open.png" /> |

| **Mac** | **Windows** (beta) |
|---|---|
| `git clone https://github.com/srevueltadev/claude-viernes.git && cd claude-viernes && ./install.sh --login` · [details](#install-on-a-mac) | **[⬇ Download ClaudeViernes.exe](https://github.com/srevueltadev/claude-viernes/releases/download/windows-v0.3.0-beta/ClaudeViernes.exe)** and open it · [details](#install-on-windows) |

**Website:** https://srevueltadev.github.io/claude-viernes/

> Built on [Touchbar Claude](https://github.com/nokzon/touchbar-claude) by [Janelle Tan](https://github.com/nokzon) (MIT). The mascot, its animations and the session tracking are hers.

<br>

## Where it lives

| Your computer | Where Claude Viernes shows up |
|---|---|
| **MacBook Pro with a Touch Bar** (13", 15", 16", 2016–2022) | On the **Touch Bar**, with a mascot in the Control Strip. Prefer the screen? Menu bar icon → *Show at top of screen instead* |
| **MacBook with a notch** (MacBook Pro 14"/16" from 2021, MacBook Air from 2022) | **Around the notch**: the mascot on its left, the status on its right |
| **Any other Mac** (MacBook Air up to 2020, MacBook, iMac, Mac mini, Mac Studio, Mac Pro) | A **black pill at the top centre** of the screen |
| **Windows 10 or 11** (64-bit) | A **pill just above the taskbar**. Drag it anywhere you like, or hang it from the top of the screen |

Closed, the pill shows the mascot, what Claude is doing and for how long (`!` when Claude needs you, `✓` when it's done). **Hover or click** it to open the pages. It opens by itself while Claude asks for permission, and for a moment when Claude is done. It never takes your keyboard, so commands always go to Claude.

| Mac, closed | Windows, closed |
|:---:|:---:|
| <img width="280" alt="Closed on a Mac: the mascot, Stewing, 10m" src="docs/images/island-closed.png" /> | <img width="300" alt="Closed on Windows, above the taskbar: the mascot, Thinking, 2m" src="docs/images/windows-closed.png" /> |

<br>

## The pages

The buttons on the right switch pages: **mascot** (Status), **/** (Commands), **dots** (Sessions) and **bars** (Stats).

#### Status

What Claude is doing right now, with its own animation for building, reading, writing, running commands, searching, browsing and subagents.

It also shows the file Claude is working on (`Editing main.swift`) or what its command does. While Claude works, the right side shows its **task list** (`TASKS 2/5`, a progress bar and the task it's on) and **⏹ Stop**: tap it, then tap **Stop?** to interrupt Claude (it presses Esc in that session). Run `./install.sh` again after updating (Mac), so the hook records the file; on Windows the new version's hooks do it.

Tap the file's name (`Editing main.swift`) to open it in your editor: the one running Claude (VS Code, Cursor...), else one that's open, else the file's default app. To pick one: `defaults write com.touchbarclaude.app editor <bundle id>` on a Mac, or a string value `Editor` (a command such as `code`, or a full path) in `HKEY_CURRENT_USER\Software\ClaudeViernes` on Windows. When Claude is done, the bar sums up the turn: `Finished in 3m · 2 files +6 −5` (edits made through shell commands aren't counted), and tapping it opens that turn's `git diff` in your editor.

#### Sessions

One button per open Claude Code session: the project and branch (or, on a Mac, the chat's title in the Claude app), a dot for its state (amber needs you, clay working, green done) and how long it's been working. Tap one to jump to its terminal, editor window or Claude app chat. A session that asks for permission has its own ✓ and ✕.

The × next to a session closes it: the bar asks *Close claude-viernes (main)?* with Close and Cancel right there (it cancels itself after 5 s). Claude Code quits in that session; the conversation is kept, and /resume brings it back.

| Mac | Windows |
|:---:|:---:|
| <img width="420" alt="Mac status page: the mascot and Running a command" src="docs/images/page-status.png" /> | <img width="420" alt="Windows status page: the mascot, Thinking, Running a command" src="docs/images/windows-status.png" /> |

#### Needs you: ✓ Yes / ✕ No

When Claude asks for permission it pulses amber and shows **✓ Yes** and **✕ No**. They bring that session to the front and press **Return** (Yes) or **Esc** (No), exactly as if you'd answered it yourself.

| Mac | Windows |
|:---:|:---:|
| <img width="420" alt="Mac: Needs you, with Yes and No buttons" src="docs/images/mac-waiting.png" /> | <img width="420" alt="Windows: Needs you, with Yes and No buttons" src="docs/images/windows-waiting.png" /> |

#### / Commands

Every slash command: Claude Code's built-ins (`/compact`, `/clear`, `/context`, `/usage`, `/model`...), **your** commands and skills, the **project's** `.claude/commands`, and the skills of the **plugins** you've turned on. Click one and it's typed into the window running Claude; you press Return, or turn on **Run slash commands right away** to send it too. Where there's no terminal (the Claude app, the VS Code panel), terminal-only commands are left out.

| Mac | Windows |
|:---:|:---:|
| <img width="420" alt="Mac commands page: compact, clear, context, usage, model, rewind, resume" src="docs/images/page-commands.png" /> | <img width="420" alt="Windows commands page: every slash command as a button" src="docs/images/windows-commands.png" /> |

Colours: white for built-ins, gold for the project's, coral for yours, blue for plugins.

The row starts with **⧉ Copy reply** and **⧉ Copy code** (Claude's last reply or code block, to the clipboard) and the **permission mode** button (`⇧⇥ Plan`: it presses Shift+Tab, as you would), then the commands you used last (from Claude Code's history, on a warmer background), then your **quick replies** in green: messages sent with one tap, one per line in `~/.claude/claudebar/replies.txt` (menu bar or tray icon → *Edit Quick Replies…*), then **Opus / Sonnet / Haiku** (the session's model lit up).

#### Stats

**5-hour and weekly plan usage** (with a bar that turns yellow, then red, and when each resets), how full the **context** is, and **today's tokens, prompts and sessions** across every session. Plan usage is account-wide, so it shows even when you work in the Claude app. Usage limits only exist for Claude subscriptions, not API keys.

| Mac | Windows |
|:---:|:---:|
| <img width="420" alt="Mac stats page: 5 hours 3 percent, week 23 percent, context 234k of 1M, 11.6M tokens today, 4 prompts" src="docs/images/page-stats.png" /> | <img width="420" alt="Windows stats page: 5 hours, week, context, tokens today, prompts, sessions" src="docs/images/windows-stats.png" /> |

<br>

## Mac and Windows side by side

| | Mac | Windows (beta) |
|---|:---:|:---:|
| Live status and the mascot's animations | ✓ | ✓ |
| Status, Commands and Stats pages | ✓ | ✓ |
| ✓ Yes / ✕ No when Claude asks | ✓ | ✓ |
| Opens by itself when Claude needs you | ✓ | ✓ |
| Comes and goes with Claude | ✓ | ✓ |
| Checks for updates, updates after you say yes | ✓ | ✓ |
| What it asks for, the file it's on, tasks and ⏹ Stop | ✓ | ✓ |
| Sessions page (jump, answer, close) | ✓ | ✓ |
| Recent commands, quick replies, copy reply / code, mode and model buttons | ✓ | ✓ |
| Open the file, or the turn's diff | ✓ | ✓ |
| Sounds and notifications, only for sessions you're not looking at | ✓ | ✓ (no Allow / Deny buttons in them) |
| Keyboard shortcuts from any app | ⌃⌥⌘ + key | Ctrl+Alt+Shift + key |
| Voice and the 5-hour alert | ✓ | ✓ |
| Focus (25 min with no voice, sounds or pop-ups) | ✓ | ✓ |
| The assistant (“Viernes”) | ✓ | ✓ (beta) |
| /compact button, context line, a fright when a command fails, coffee breaks | ✓ | ✓ |
| Touch Bar (swipe sessions, hold to talk) | ✓ | – |
| Drag it anywhere | – | ✓ |

<br>

## More, on Mac and Windows

- **What it asks for:** while Claude needs you, the bar says what ✓ Yes would allow (`Allow? $ rm -rf build`, `Allow? Edit main.swift`). On the Sessions page, each session that asks has its own ✓ and ✕.
- **Keyboard shortcuts, from any app:** Yes, No, Stop and jump to the session. Mac: ⌃⌥⌘Y, ⌃⌥⌘N, ⌃⌥⌘. and ⌃⌥⌘J. Windows: Ctrl+Alt+Shift+Y, N, . and J, plus Ctrl+Alt+Shift+F for a focus. Turn them off in the menu bar or tray icon's menu.
- **Notifications** when Claude needs you, and a note when it's done, only for sessions in a window you're not looking at. On a Mac they have Allow / Deny buttons; on Windows, a click jumps to the session (and the shortcuts answer it).
- **Sounds** when Claude needs you (on by default) and when it finishes (off by default).
- **Voice:** *Voice → Speak* in the menu. It says when Claude needs you and what for, when it's done and how many files changed, and when the 5-hour limit passes 90%, in Spanish or English, with the most natural voice you have installed. Mac: download Premium or Enhanced ones in System Settings → Accessibility → Spoken Content → System voice → Manage Voices (*Voice → Get Better Voices…*), or pick *System voice* to use a Siri voice chosen there. Windows: add voices in Settings → Time & language → Speech (*Voice → Get More Voices…*).
- **Context nearly full:** past 80%, while Claude is free, a `/compact 86%` button runs /compact in that session. A thin line under the closed pill (Windows) or along the Touch Bar (Mac) fills with the context used.
- **5-hour limit:** at 90% used the bar shows `5h 92% ↻38m` (and the closed pill `92%`), with one notification per window.
- **Diff of the turn:** tap `Finished in 3m · 2 files +6 −5` to open those files' `git diff` in your editor.
- **A fright:** when a command fails, the mascot shivers, sweats and shows a red "!". On long jobs it takes a coffee break.
- **Claude's own words:** while it works, the subtitle takes turns with the latest thing Claude wrote ("I'll check the tests first…").
- **Focus:** menu → *Focus for 25 min*: no voice, sounds, notifications or pop-ups meanwhile (it still shows what's going on). When it ends, it tells you what happened: how many tasks Claude finished and where, and which sessions need you. The system's own quiet times count too (a Mac Focus; on Windows, presenting or a full-screen app). Another length: `defaults write com.touchbarclaude.app focus.minutes 50` on a Mac, a string value `FocusMinutes` in `HKEY_CURRENT_USER\Software\ClaudeViernes` on Windows.
- **Pop up when status changes** (menu): turn it off and the pill stays closed until you hover it.
- **Sleep at night** (Windows menu; on a Mac `defaults write com.touchbarclaude.app nightMode -bool NO`): from 11 pm to 6 am the idle mascot sleeps.

### On the Touch Bar

- **Focus key** on the left, where the system would put ✕: a tap starts a focus (the bar counts down). Tap it again, then **End?**, to stop early.
- **Swipe across the mascot** to show the next or previous session (its status, tasks and context) for a while; a tap jumps to it.
- **Hold the mascot and talk:** let go and what you said is sent to Claude (asks for microphone and speech recognition access once).
- **Context strip:** a thin line along the bottom that fills with the context used, green, then amber past 60%, red past 80%. Also under the Control Strip mascot, with a badge counting the sessions that need you.
- **The page takes on the state's colour:** a calm blue while Claude works, a green flash when it's done (amber pulse while it asks).

### Viernes, the voice assistant

Menu bar or tray icon → *Assistant: answers to “Viernes”* (off by default: the microphone stays open while it's on, with the system's microphone indicator). Say its name and talk freely:

- What isn't a quick question goes to Claude as you said it ("Viernes, ¿puedes hacer commit?"), and when Claude is done, Viernes reads the answer out. Then it keeps listening a few seconds without the name, so the conversation goes on.
- If Claude asks for permission in a turn you started by voice, Viernes asks you, and you answer "sí" or "no".
- It answers right away: "¿cómo vas?" (the task, its progress and what Claude is doing), "¿cuánto contexto llevo?", "¿cómo va el límite?", "¿qué dijo?", "¿cuántas sesiones?", and "detente" stops Claude.
- Speech is recognised on the computer (no audio leaves it). Another name: `defaults write com.touchbarclaude.app assistant.name "Jarvis"` on a Mac, a string value `AssistantName` in `HKEY_CURRENT_USER\Software\ClaudeViernes` on Windows.
- **On Windows it's a beta:** it uses Windows' own speech recognition, which needs a recognizer for your language (Settings → Time & language → Speech, or Language → your language → Speech). If there's none it says so and stays off.

## Install on a Mac

You need macOS 12 or later and the Xcode Command Line Tools (`xcode-select --install`) or Xcode.

```bash
git clone https://github.com/srevueltadev/claude-viernes.git
```

```bash
cd claude-viernes
```

```bash
./install.sh --login
```

This builds Claude Viernes, copies it to `/Applications`, adds the Claude Code hooks to `~/.claude/settings.json` (a backup is saved next to it as `settings.json.claudebar-backup`), and starts it, now and every time you log in. From then on it appears whenever Claude is running. Leave off `--login` to start it yourself. Sessions you already had open in Terminal pick up the status line when you restart them.

**Allow typing commands (one time).** The first time you click a command or ✓ Yes / ✕ No, macOS asks to let Claude Viernes control your computer: turn it on in **System Settings → Privacy & Security → Accessibility**, then click again. If you have an Apple Development certificate (any Xcode sign-in gives you one), the build is signed with it, so you only allow it once. Without one, run `./make-signing-cert.sh` once before `./install.sh`.

**Already have a status line?** The installer leaves yours in place, so the context limit and usage won't show. To get both, add this near the top of your status line script:

```bash
input=$(cat)
[ -x "$HOME/.claude/claudebar/claudebar-statusline.sh" ] && printf '%s' "$input" | "$HOME/.claude/claudebar/claudebar-statusline.sh"
```

If your script already has a line like `input=$(cat)`, add only the second line below it, using your own variable name. Thanks to [@TheIrrelevant](https://github.com/TheIrrelevant) for the tip!

<br>

## Install on Windows

You need **Windows 10 or 11 (64-bit)** and [Claude Code](https://docs.claude.com/en/docs/claude-code/setup).

1. **[Download ClaudeViernes.exe](https://github.com/srevueltadev/claude-viernes/releases/download/windows-v0.3.0-beta/ClaudeViernes.exe)** (about 70 MB, no .NET install needed).
2. Open it. Windows may say **"Windows protected your PC"** because the beta isn't code-signed yet: click **More info → Run anyway**.
3. Click **Yes** to install. It copies itself to `%LOCALAPPDATA%\ClaudeViernes`, connects to Claude Code (it adds hooks to `%USERPROFILE%\.claude\settings.json`, with a backup saved next to it) and starts when you log in.
4. Start a new Claude Code session and look above your taskbar.

The Windows version is a beta: it's tested on Windows with simulated Claude Code sessions ([test script](windows/tests/test.ps1)), but hasn't been used much with real ones yet. Please [open an issue](https://github.com/srevueltadev/claude-viernes/issues) with a screenshot if something looks off.

<br>

## Everyday use (๑'ᵕ'๑)⸝*

| | Mac (menu bar icon) | Windows (tray icon, right-click) |
|---|---|---|
| Show or hide it | Show / Hide | Show / Hide Claude Viernes |
| Where it sits | Show at top of screen instead (Touch Bar Macs) | Position, or just drag it |
| Send commands without pressing Return | Run slash commands right away | Run slash commands right away |
| Only while Claude is running | Only while Claude is running | Only while Claude is running |
| Get told | Sound when Claude needs you / finishes, Notify…, Voice | the same |
| Pop up by itself | Pop up when status changes | Pop up when status changes |
| Shortcuts | Shortcuts: ⌃⌥⌘Y… | Shortcuts: Ctrl+Alt+Shift + Y… |
| Quiet for a while | Focus for 25 min | Focus for 25 min |
| The assistant | Assistant: answers to “Viernes” | Assistant: answers to “Viernes” |
| Quick replies | Edit Quick Replies… | Edit Quick Replies… |
| See the animations | Preview animation | Preview animation |
| Updates | Check for Updates…, Check for updates automatically | Check for Updates…, Check for updates automatically |
| Quit | Quit Claude Viernes | Quit Claude Viernes |

**Comes and goes with Claude.** Claude Viernes shows up when you open the Claude desktop app or start `claude` in a terminal or editor. A few seconds after they've all closed it goes away completely, and sleeps at about 0.1% CPU until Claude starts again.

<br>

## Updating 〜⁠(⁠꒪⁠꒳⁠꒪⁠)⁠〜

Claude Viernes checks GitHub **once a day** and **asks before updating**:

- **Mac:** a **dot** appears on its menu bar icon, with **Update Claude Viernes…** in the menu. It pulls the new version, rebuilds and restarts after you confirm. By hand: `cd claude-viernes && git pull && ./install.sh --login` (an older install under another name? `./install.sh` replaces it).
- **Windows:** a notification and **Update to …** in the tray menu. It downloads the new `ClaudeViernes.exe`, checks it against the release's SHA-256, and restarts after you say yes. (0.1.0 can't update itself: download the latest once and open it.)

To hear about new versions, click **Watch → Custom → Releases** at the top of the GitHub page.

<br>

## What the mascot does (╭ರ_•́)

#### Ready

<img width="1085" height="30" alt="Ready" src="https://github.com/user-attachments/assets/058f16f5-76c1-4f45-9292-b77e7c42cda8" />

#### Building

<img width="1085" height="30" alt="Building" src="https://github.com/user-attachments/assets/f3cc5c26-6fd3-4e77-859f-e0691de239e5" />

#### Needs you

<img width="1085" height="30" alt="Needs you" src="https://github.com/user-attachments/assets/0b59dc49-53f1-4e6f-96f6-c5e7075de15d" />

#### Done

<img width="1085" height="30" alt="Done" src="https://github.com/user-attachments/assets/a2861c89-4eed-4410-bb4d-6cda91e292b5" />

It also takes a coffee break on long jobs, celebrates a `git push`, commit or passing tests, and sleeps at night. On Windows the animations are rendered from the same Mac drawing code, so the mascot looks the same everywhere.

- **Click** the mascot to jump back to your Claude session.
- **Hold** it (Mac) for details: model and effort, context, usage, project and branch.

<br>

## Uninstall (•́ ᴖ •̀)

- **Mac:** `./install.sh --uninstall` removes the app, the hooks, the status line, the login item and its files in `~/.claude/claudebar`.
- **Windows:** right-click the tray icon → **Uninstall Claude Viernes…** removes the hooks (your other Claude Code settings stay), the login item and the app.

You can also turn Claude Viernes off in Privacy & Security → Accessibility on the Mac.

<br>

## How it works

- Claude Code's **hooks** tell Claude Viernes what each session is doing: `hooks/claudebar-hook.sh` on the Mac, `ClaudeViernes.exe --hook` on Windows. Both write the same files to `~/.claude/claudebar`.
- A **status line** saves what Claude Code gives status lines (plan usage, context window). It prints nothing.
- The app reads those files, the session transcripts in `~/.claude/projects` and the Claude app's own files. Its only network use is checking GitHub for updates once a day, which you can switch off.

| Where | What's in it |
|---|---|
| `Sources/` | The Mac app (Swift): `main.swift` (Touch Bar, pages, menu), `Island.swift` (top of the screen), `Mascot.swift` (the mascot), `Commands.swift`, `Stats.swift`, `Details.swift`, `Desktop.swift`, `Presence.swift`, `Updater.swift` |
| `hooks/`, `install.sh`, `build.sh` | The Mac hooks and installer |
| `windows/ClaudeViernes/` | The Windows app (C#, WPF): `Pill.cs`, `TrayApp.cs`, `Hook.cs`, `StatusModel.cs`, `Transcript.cs` (tasks, changes, Claude's words), `Extras.cs` (sounds, shortcuts, focus, voice, the assistant, opening files), `Commands.cs`, `Stats.cs`, `Updater.cs`, `Setup.cs` |
| `windows/tools/export-sprites.sh` | Renders the Mac mascot's animations into sprite sheets for Windows |
| `windows/tests/test.ps1`, `.github/workflows/windows.yml` | Builds and tests the Windows app on a real Windows machine on every change |

Building the Windows app yourself: `dotnet publish windows/ClaudeViernes/ClaudeViernes.csproj -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true` (on Windows, a Mac or Linux with the .NET 9 SDK).

<br>

## Questions

**What is Claude Viernes?** A free, open-source companion app for Claude Code. A little animated mascot shows what Claude Code is doing right now, every slash command is one click away, and your 5-hour and weekly plan usage is always in view. It works with Claude Code in Terminal, VS Code and the Claude desktop app.

**Does it work on Windows?** Yes, in beta: on Windows 10 and 11 it's a small pill just above the taskbar that you can drag anywhere. [Download ClaudeViernes.exe](https://github.com/srevueltadev/claude-viernes/releases/download/windows-v0.3.0-beta/ClaudeViernes.exe) and open it.

**Do I need a Touch Bar?** No. On MacBooks with a Touch Bar it lives on the Touch Bar; on every other Mac it sits at the top of the screen, around the notch if there is one.

**Is it free?** Yes, MIT-licensed. It runs on your computer and only goes online to check GitHub for updates.

**Is it made by Anthropic?** No. Claude Viernes is an independent open-source project, built on Touchbar Claude by Janelle Tan, and not affiliated with Anthropic.

<br>

## License

Original [Touchbar Claude](https://github.com/nokzon/touchbar-claude) made by [Janelle Tan](https://github.com/nokzon). Claude Viernes by [Santiago Revuelta](https://github.com/srevueltadev). Released under the [MIT License](LICENSE).

If you share or build on this, please keep the copyright notice and link back to both.
