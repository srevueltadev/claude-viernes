#!/bin/sh
# Claude Viernes hook: records what each Claude Code session is doing.
# Usage (from Claude Code hooks): claudebar-hook.sh idle|working|waiting|done|end
# Writes ~/.claude/claudebar/sessions/<session_id> as: state since workStart updated tool detail
# (detail, only with a tool: the file it works on, or what a command does; it may contain spaces)
# Must stay silent on stdout (UserPromptSubmit output would be added to the prompt).

state="$1"
dir="$HOME/.claude/claudebar/sessions"
mkdir -p "$dir" 2>/dev/null

input=$(cat)
field() { printf '%s' "$input" | plutil -extract "$1" raw -o - - 2>/dev/null || true; }
sid=$(field session_id)
case "$sid" in *"Could not extract"*) sid="" ;; esac
tool=$(field tool_name)
case "$tool" in *"Could not extract"*) tool="" ;; esac
tool=$(printf '%s' "$tool" | tr -cd 'A-Za-z0-9_.-')

# What the tool is working on, for the bar: the file (its full path, so the bar can open it), or what a command does.
# Asking for permission, a command shows itself, not its description: you see what you'd allow.
detail=""
case "$tool" in
  Read|Edit|MultiEdit|Write) detail=$(field tool_input.file_path) ;;
  NotebookEdit) detail=$(field tool_input.notebook_path) ;;
  Bash)
    [ "$state" = "waiting" ] || detail=$(field tool_input.description)
    case "$detail" in ""|*"Could not extract"*)
      detail=$(field tool_input.command)
      case "$detail" in ""|*"Could not extract"*) detail="" ;; *) detail="\$ $detail" ;; esac ;;
    esac ;;
  WebFetch) detail=$(field tool_input.url) ;;
  WebSearch) detail=$(field tool_input.query) ;;
  Grep|Glob) detail=$(field tool_input.pattern) ;;
esac
case "$detail" in *"Could not extract"*) detail="" ;; esac
# One line, no control characters, not too long (in characters, not bytes).
detail=$(printf '%s' "$detail" | head -n 1 | tr -d '\000-\037' | awk '{ print substr($0, 1, 80) }')
[ -z "$sid" ] && sid=default
sid=$(printf '%s' "$sid" | tr -cd 'A-Za-z0-9_-')
f="$dir/$sid"

# A tool that failed (the mascot gets a fright). Interruptions you made yourself don't count.
if [ "$(field hook_event_name)" = "PostToolUseFailure" ] && [ "$(field is_interrupt)" != "true" ]; then
  mkdir -p "$HOME/.claude/claudebar/events" 2>/dev/null
  printf 'fail %s\n' "$(date +%s)" >> "$HOME/.claude/claudebar/events/$sid"
fi

# Milestones for the "done" celebration: a successful git push / git commit / test run.
# PostToolUse only fires when the tool succeeded (failures go to PostToolUseFailure).
if [ "$tool" = "Bash" ] && [ "$(field hook_event_name)" = "PostToolUse" ]; then
  cmd=$(field tool_input.command)
  kind=""
  case "$cmd" in
    *"git push"*) kind=push ;;
    *"git commit"*) kind=commit ;;
    *"npm test"*|*"npm run test"*|*"pnpm test"*|*"pnpm run test"*|*"yarn test"*|*"bun test"*|*pytest*|*"go test"*|*"cargo test"*|*"swift test"*|*vitest*|*jest*|*"xcodebuild test"*|*rspec*|*phpunit*|*"mix test"*|*"dotnet test"*) kind=tests ;;
  esac
  if [ -n "$kind" ]; then
    mkdir -p "$HOME/.claude/claudebar/events" 2>/dev/null
    printf '%s %s\n' "$kind" "$(date +%s)" >> "$HOME/.claude/claudebar/events/$sid"
  fi
fi

# Remember where this session's transcript lives (the app reads model + token usage from it).
meta="$HOME/.claude/claudebar/meta"
transcript=$(field transcript_path); case "$transcript" in *"Could not extract"*) transcript="" ;; esac
cwd=$(field cwd); case "$cwd" in *"Could not extract"*) cwd="" ;; esac
if [ -n "$transcript" ] && [ "$state" != "end" ]; then
  mkdir -p "$meta" 2>/dev/null
  # Lines 3-4: the app hosting this session (so tapping the bar can bring it forward).
  # Worked out once per session: bundle id the app passed down, and our ancestor pids.
  app=""; chain=""
  if [ -f "$meta/$sid" ]; then
    app=$(sed -n 3p "$meta/$sid"); chain=$(sed -n 4p "$meta/$sid")
  fi
  if [ -z "$chain" ]; then
    app=$(printf '%s' "${__CFBundleIdentifier:-}" | tr -cd 'A-Za-z0-9._-')
    p=$PPID; i=0
    while [ -n "$p" ] && [ "$p" -gt 1 ] 2>/dev/null && [ $i -lt 15 ]; do
      chain="$chain $p"
      p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')
      i=$((i + 1))
    done
    chain=${chain# }
  fi
  # Lines 5-6: project and git branch. Read here because this runs inside Terminal or Claude, which
  # already have access to the folder; the app reading it could bring up a macOS permission prompt.
  project=${cwd##*/}; branch=""
  if [ -n "$cwd" ]; then
    { read -r top; read -r common; read -r ref; } <<GIT
$(unset GIT_DIR GIT_WORK_TREE; git -C "$cwd" rev-parse --show-toplevel --git-common-dir --symbolic-full-name HEAD 2>/dev/null)
GIT
    case "$top" in /*) project=${top##*/} ;; esac
    case "$common" in /*/.git) common=${common%/.git}; project=${common##*/} ;; esac   # worktree: name the main repository
    case "$ref" in refs/heads/*) branch=${ref#refs/heads/} ;; esac                     # otherwise not on a branch
  fi
  # Line 7: the project's own slash commands and skills (names only), for the Touch Bar command list.
  # Listed here for the same reason: the app reading the project folder could bring up a permission prompt.
  pcmds=""
  for root in "$cwd" "$top"; do
    [ -n "$root" ] || continue
    for cf in "$root"/.claude/commands/*.md; do [ -f "$cf" ] && { n=${cf##*/}; pcmds="$pcmds ${n%.md}"; }; done
    for cf in "$root"/.claude/skills/*/SKILL.md; do [ -f "$cf" ] && { n=${cf%/SKILL.md}; pcmds="$pcmds ${n##*/}"; }; done
    [ "$top" = "$cwd" ] && break
  done
  # Line 8: how Claude Code was started (cli, claude-vscode, claude-desktop...), so the Touch Bar can
  # leave out terminal-only commands where there's no terminal (the VS Code panel, the Claude app).
  entry=$(printf '%s' "${CLAUDE_CODE_ENTRYPOINT:-}" | tr -cd 'A-Za-z0-9._-')
  # Line 9: the permission mode (default, acceptEdits, plan...), for the bar's mode button.
  mode=$(field permission_mode); case "$mode" in *"Could not extract"*) mode="" ;; esac
  mode=$(printf '%s' "$mode" | tr -cd 'A-Za-z0-9_-')
  printf '%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n' "$transcript" "$cwd" "$app" "$chain" "$project" "$branch" "${pcmds# }" "$entry" "$mode" > "$meta/$sid"
fi

if [ "$state" = "end" ]; then
  rm -f "$f" "$HOME/.claude/claudebar/meta/$sid" "$HOME/.claude/claudebar/events/$sid"
  exit 0
fi

now=$(date +%s)
pstate=""; psince=$now; pwork=$now; ptool=""; pdetail=""
if [ -f "$f" ]; then
  read -r pstate psince pwork _pupdated ptool pdetail < "$f"
fi
# The permission notice comes after the request and names no tool: keep what the request said.
if [ "$state" = "waiting" ] && [ -z "$tool" ] && [ "$pstate" = "waiting" ]; then
  tool=$ptool; detail=$pdetail
fi

since=$now; work=$now
case "$state" in
  working)
    if [ "$pstate" = "working" ] || [ "$pstate" = "waiting" ]; then work=$pwork; fi
    [ "$pstate" = "working" ] && since=$psince
    ;;
  waiting|done)
    if [ "$pstate" = "working" ] || [ "$pstate" = "waiting" ]; then work=$pwork; fi
    [ "$pstate" = "$state" ] && since=$psince
    ;;
esac

[ -n "$tool" ] || detail=""   # the app reads the detail after the tool: never without one
printf '%s %s %s %s %s %s\n' "$state" "$since" "$work" "$now" "$tool" "$detail" > "$f.tmp" && mv -f "$f.tmp" "$f"
exit 0
