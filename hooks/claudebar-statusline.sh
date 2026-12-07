#!/bin/sh
# Claude Viernes status line: saves what Claude Code passes to status lines (plan usage limits,
# cost, context) so the Touch Bar details view can show it. Prints nothing, so the
# status line itself stays empty.
dir="$HOME/.claude/claudebar/status"
mkdir -p "$dir" 2>/dev/null
input=$(cat)
sid=$(printf '%s' "$input" | plutil -extract session_id raw -o - - 2>/dev/null || true)
case "$sid" in *"Could not extract"*|"") sid=default ;; esac
sid=$(printf '%s' "$sid" | tr -cd 'A-Za-z0-9_-')
printf '%s' "$input" > "$dir/$sid.tmp" && mv -f "$dir/$sid.tmp" "$dir/$sid.json"
# Tag the snapshot with the account that is logged in, so after you switch accounts the Touch Bar
# never shows the previous account's plan usage.
cfg="${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json"; [ -f "$cfg" ] || cfg="$HOME/.claude.json"
acct=$(plutil -extract oauthAccount.accountUuid raw -o - "$cfg" 2>/dev/null | tr -cd 'A-Za-z0-9-')
printf '%s' "$acct" > "$dir/$sid.account.tmp" && mv -f "$dir/$sid.account.tmp" "$dir/$sid.account"
exit 0
