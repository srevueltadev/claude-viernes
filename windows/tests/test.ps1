# Tests Claude Viernes for Windows on a real Windows machine (GitHub Actions runs this):
#   pwsh windows/tests/test.ps1 -Exe dist/ClaudeViernes.exe -Out shots
# Uses a throwaway Claude folder (CLAUDE_CONFIG_DIR), never the real ~/.claude.
param([Parameter(Mandatory)] [string] $Exe, [Parameter(Mandatory)] [string] $Out)
$ErrorActionPreference = 'Stop'
$Exe = (Resolve-Path $Exe).Path
New-Item -ItemType Directory -Force $Out | Out-Null
$Out = (Resolve-Path $Out).Path
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("cb-" + [guid]::NewGuid())
$env:CLAUDE_CONFIG_DIR = Join-Path $tmp 'claude'
New-Item -ItemType Directory -Force $env:CLAUDE_CONFIG_DIR | Out-Null
$bar = Join-Path $env:CLAUDE_CONFIG_DIR 'claudebar'
$failures = @()
function Check($ok, $what) { if ($ok) { Write-Host "PASS  $what" } else { Write-Host "FAIL  $what"; $script:failures += $what } }

# Runs ClaudeViernes.exe like Claude Code does: JSON on stdin, waits for it to finish.
function Invoke-Buddy([string[]] $argv, [string] $json) {
    $in = Join-Path $tmp 'stdin.json'
    Set-Content -Path $in -Value $json -NoNewline -Encoding utf8NoBOM
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $p = Start-Process -FilePath $Exe -ArgumentList $argv -RedirectStandardInput $in -NoNewWindow -Wait -PassThru
    $sw.Stop()
    return @{ Code = $p.ExitCode; Ms = $sw.ElapsedMilliseconds }
}

# --- Hook -------------------------------------------------------------------------------------------
$repo = (Resolve-Path "$PSScriptRoot/../..").Path   # a git checkout: the hook should find its branch
$hookJson = @{ session_id = 'test-1'; tool_name = 'Bash'; hook_event_name = 'PreToolUse'; cwd = $repo
               transcript_path = (Join-Path $tmp 't.jsonl') } | ConvertTo-Json -Compress
$r = Invoke-Buddy @('--hook', 'working') $hookJson
$state = Get-Content (Join-Path $bar 'sessions/test-1') -Raw
Check ($r.Code -eq 0 -and $state -match '^working \d+ \d+ \d+ Bash') "hook writes the working state ($($state.Trim()))"
Write-Host "      hook took $($r.Ms) ms (first run)"
$r2 = Invoke-Buddy @('--hook', 'working') $hookJson
Write-Host "      hook took $($r2.Ms) ms (second run)"
Check ($r2.Ms -lt 1500) "hook is quick enough ($($r2.Ms) ms)"
$meta = Get-Content (Join-Path $bar 'meta/test-1')
$branch = (git -C $repo rev-parse --abbrev-ref HEAD).Trim()
Check ($meta[4] -eq (Split-Path $repo -Leaf) -and $meta[5] -eq $branch) "hook records project and branch ($($meta[4]) / $($meta[5]), git says $branch)"

$push = @{ session_id = 'test-1'; tool_name = 'Bash'; hook_event_name = 'PostToolUse'; tool_input = @{ command = 'git push origin main' } } | ConvertTo-Json -Compress
Invoke-Buddy @('--hook', 'working') $push | Out-Null
Check ((Get-Content (Join-Path $bar 'events/test-1') -Raw) -match '^push \d+') 'hook notes a git push for the celebration'

# What the tool works on: the file, or what a command does; a command asking for permission shows itself.
$edit = @{ session_id = 'test-1'; tool_name = 'Edit'; hook_event_name = 'PreToolUse'; tool_input = @{ file_path = 'C:\src\app\main.cs' } } | ConvertTo-Json -Compress
Invoke-Buddy @('--hook', 'working') $edit | Out-Null
$state = (Get-Content (Join-Path $bar 'sessions/test-1') -Raw).Trim()
Check ($state -match '^working \d+ \d+ \d+ Edit C:\\src\\app\\main\.cs$') "hook records the file Claude edits ($state)"
$ask = @{ session_id = 'test-1'; tool_name = 'Bash'; hook_event_name = 'PermissionRequest'; permission_mode = 'acceptEdits'; cwd = $repo
          transcript_path = (Join-Path $tmp 't.jsonl'); tool_input = @{ command = "rm -rf build`nsecond line"; description = 'Clean' } } | ConvertTo-Json -Compress
Invoke-Buddy @('--hook', 'waiting') $ask | Out-Null
Invoke-Buddy @('--hook', 'waiting') '{"session_id":"test-1","hook_event_name":"Notification"}' | Out-Null
$state = (Get-Content (Join-Path $bar 'sessions/test-1') -Raw).Trim()
Check ($state -match '^waiting \d+ \d+ \d+ Bash \$ rm -rf build$') "hook records what a permission request would run, and keeps it through the notice ($state)"
$meta = Get-Content (Join-Path $bar 'meta/test-1')
Check ($meta.Count -ge 10 -and $meta[9] -eq 'acceptEdits') "hook records the permission mode ($($meta[9]))"
Check ($meta[3] -match '^\d+( \d+)*$') "hook records the processes above it ($($meta[3]))"
$fail = @{ session_id = 'test-1'; tool_name = 'Bash'; hook_event_name = 'PostToolUseFailure' } | ConvertTo-Json -Compress
Invoke-Buddy @('--hook', 'working') $fail | Out-Null
Check ((Get-Content (Join-Path $bar 'events/test-1') -Raw) -match '(?m)^fail \d+') 'hook notes a failed tool for the fright'

Invoke-Buddy @('--hook', 'done') '{"session_id":"test-1"}' | Out-Null
Check ((Get-Content (Join-Path $bar 'sessions/test-1') -Raw) -match '^done ') 'hook writes the done state'
Invoke-Buddy @('--hook', 'end') '{"session_id":"test-1"}' | Out-Null
Check (-not (Test-Path (Join-Path $bar 'sessions/test-1'))) 'hook clears the session when it ends'
$r = Invoke-Buddy @('--hook', 'working') 'not json at all'
Check ($r.Code -eq 0) 'hook never fails, even on bad input'

# --- Status line -----------------------------------------------------------------------------------
$sl = '{"session_id":"test-2","rate_limits":{"five_hour":{"used_percentage":12}}}'
Invoke-Buddy @('--statusline') $sl | Out-Null
Check ((Get-Content (Join-Path $bar 'status/test-2.json') -Raw) -eq $sl) 'status line saves what Claude Code sends'

# --- Connecting to Claude Code (settings.json) ------------------------------------------------------
$settings = Join-Path $env:CLAUDE_CONFIG_DIR 'settings.json'
Set-Content $settings -Encoding utf8NoBOM -Value '{
  "model": "opus",
  "hooks": { "Stop": [ { "hooks": [ { "type": "command", "command": "echo mine" } ] } ] }
}'
Invoke-Buddy @('--connect') '' | Out-Null
$s = Get-Content $settings -Raw | ConvertFrom-Json
$stopCmds = @($s.hooks.Stop | ForEach-Object { $_.hooks.command })
Check ($s.model -eq 'opus') 'connect keeps your other settings'
Check (($stopCmds -contains 'echo mine') -and ($stopCmds | Where-Object { $_ -match 'ClaudeViernes.* --hook done' })) "connect keeps your hooks and adds its own ($($stopCmds -join ' | '))"
Check ($s.statusLine.command -match 'ClaudeViernes.* --statusline') 'connect adds the status line'
Check (Test-Path "$settings.claudebar-backup") 'connect saves a backup first'
Invoke-Buddy @('--connect') '' | Out-Null
$s = Get-Content $settings -Raw | ConvertFrom-Json
Check (@($s.hooks.Stop).Count -eq 2) 'connecting twice adds nothing twice'
Invoke-Buddy @('--disconnect') '' | Out-Null
$s = Get-Content $settings -Raw | ConvertFrom-Json
$all = (Get-Content $settings -Raw)
Check (($all -notmatch 'ClaudeViernes') -and (@($s.hooks.Stop).Count -eq 1) -and $s.model -eq 'opus') 'disconnect removes only its own hooks'
# An install under the old name (Claude Buddy): connecting replaces its hooks and status line.
Set-Content -Path $settings -Encoding utf8NoBOM -Value '{
  "hooks": { "Stop": [ { "hooks": [ { "type": "command", "command": "C:/Users/x/AppData/Local/ClaudeBuddy/ClaudeBuddy.exe --hook done" } ] } ] },
  "statusLine": { "type": "command", "command": "C:/Users/x/AppData/Local/ClaudeBuddy/ClaudeBuddy.exe --statusline" }
}'
Invoke-Buddy @('--connect') '' | Out-Null
$all = Get-Content $settings -Raw
$s = $all | ConvertFrom-Json
Check (($all -notmatch 'ClaudeBuddy') -and @($s.hooks.Stop).Count -eq 1 -and $s.statusLine.command -match 'ClaudeViernes') 'connect replaces the hooks of the old name (Claude Buddy)'


# --- Pictures of the pill, rendered by the app --------------------------------------------------------
$p = Start-Process -FilePath $Exe -ArgumentList @('--snapshot', (Join-Path $Out 'render')) -Wait -PassThru
$renders = @(Get-ChildItem (Join-Path $Out 'render') -Filter *.png -ErrorAction SilentlyContinue)
Check ($p.ExitCode -eq 0 -and $renders.Count -eq 10) "renders the pill states, Commands, Sessions and Stats pages included ($($renders.Count) pictures)"

# --- Updates: what the check finds on GitHub ---------------------------------------------------------------
$res = Join-Path $tmp 'update.txt'
Start-Process -FilePath $Exe -ArgumentList @('--check-update', $res) -Wait -NoNewWindow | Out-Null
$found = (Get-Content $res -Raw).Trim()
Write-Host "      update check as this version: $found"
Check ($found -match '^up-to-date ') 'update check: this version is the newest'
$env:CLAUDE_VIERNES_PRETEND_VERSION = '0.0.1'
Start-Process -FilePath $Exe -ArgumentList @('--check-update', $res) -Wait -NoNewWindow | Out-Null
Remove-Item Env:CLAUDE_VIERNES_PRETEND_VERSION
$found = (Get-Content $res -Raw).Trim()
Write-Host "      update check as 0.0.1: $found"
Check ($found -match '^available windows-v\d+\.\d+\.\d+\S* \S+ \d+ [0-9a-f]{64} https://github.com/') 'update check: an older version finds the release, its size and SHA-256'

# --- Typing into the window in front (slash commands) ------------------------------------------------------
Add-Type -AssemblyName System.Windows.Forms
$np = Start-Process notepad -PassThru
Start-Sleep -Seconds 2
(New-Object -ComObject WScript.Shell).AppActivate($np.Id) | Out-Null
Start-Sleep -Milliseconds 500
Start-Process -FilePath $Exe -ArgumentList @('--type', '/compact') -Wait -NoNewWindow | Out-Null
Start-Sleep -Milliseconds 400
$typed = ''
try {
    Set-Clipboard -Value 'nothing'
    $shell = New-Object -ComObject WScript.Shell
    $shell.AppActivate($np.Id) | Out-Null
    $shell.SendKeys('^a'); Start-Sleep -Milliseconds 200; $shell.SendKeys('^c'); Start-Sleep -Milliseconds 400
    $typed = (Get-Clipboard -Raw)
} catch { Write-Host "      couldn't read Notepad: $_" }
Write-Host "      Notepad says: $typed"
Check ($typed -match '/compact') 'types a slash command into the window in front'
Stop-Process -Id $np.Id -Force -ErrorAction SilentlyContinue

# --- The real app on the desktop ------------------------------------------------------------------------
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
function Shot([string] $name) {
    $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $bmp.Size)
    $bmp.Save((Join-Path $Out "$name.png"), [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
}
# A session that's been running a command for two minutes.
New-Item -ItemType Directory -Force (Join-Path $bar 'sessions') | Out-Null
$now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
Set-Content (Join-Path $bar 'sessions/live') "working $now $($now - 125) $now Bash" -NoNewline
foreach ($case in @(@{ name = 'desktop-closed'; argv = @('--no-setup', '--always') },
                    @{ name = 'desktop-open'; argv = @('--no-setup', '--always', '--expanded') },
                    @{ name = 'desktop-top-open'; argv = @('--no-setup', '--always', '--expanded', '--dock', 'top') })) {
    $app = Start-Process -FilePath $Exe -ArgumentList $case.argv -PassThru
    Start-Sleep -Seconds 5
    Shot $case.name
    Check (-not $app.HasExited) "app keeps running ($($case.name))"
    if (-not $app.HasExited) { Stop-Process -Id $app.Id -Force }
    Start-Sleep -Seconds 1
}

# --- Mouse: hover opens it, the page buttons work, and it can be dragged anywhere ---------------------------
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class Mouse {
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, int dx, int dy, uint d, IntPtr e);
  public static void Down() { mouse_event(0x0002, 0, 0, 0, IntPtr.Zero); }
  public static void Up() { mouse_event(0x0004, 0, 0, 0, IntPtr.Zero); }
  public static void Click(int x, int y) { SetCursorPos(x, y); System.Threading.Thread.Sleep(150); Down(); System.Threading.Thread.Sleep(80); Up(); }
}
'@
$reg = 'HKCU:\Software\ClaudeViernes'
Remove-ItemProperty -Path $reg -Name Dock, PillX, PillY, PillAnchor -ErrorAction SilentlyContinue
$app = Start-Process -FilePath $Exe -ArgumentList @('--no-setup', '--always') -PassThru
Start-Sleep -Seconds 4
$wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea   # 100% scaling on the test machine: pixels = WPF units
$cx = [int]($wa.Left + $wa.Width / 2); $cy = [int]($wa.Bottom - 10 - 20)   # the closed pill, just above the taskbar
# Drag it up and to the left.
[Mouse]::SetCursorPos($cx, $cy); Start-Sleep -Milliseconds 100; [Mouse]::Down()
for ($i = 1; $i -le 6; $i++) { [Mouse]::SetCursorPos($cx - $i, $cy - $i); Start-Sleep -Milliseconds 30 }   # a hand starts slowly
for ($i = 1; $i -le 20; $i++) { [Mouse]::SetCursorPos([int]($cx + (320 - $cx) * $i / 20), [int]($cy + (180 - $cy) * $i / 20)); Start-Sleep -Milliseconds 25 }
[Mouse]::Up()
Start-Sleep -Milliseconds 600
[Mouse]::SetCursorPos(5, $wa.Bottom - 5)   # out of the way
Start-Sleep -Seconds 2
Shot 'moved'
$saved = Get-ItemProperty -Path $reg -ErrorAction SilentlyContinue
Write-Host "      after the drag: Dock=$($saved.Dock) PillX=$($saved.PillX) PillY=$($saved.PillY) anchor=$($saved.PillAnchor)"
Check ($saved.Dock -eq 'custom' -and [math]::Abs([double]$saved.PillY - 160) -lt 40) 'dragging moves the pill and remembers the spot'
# Hover: it opens. Then the page buttons (right edge of the open pill: Status, Commands, Sessions, Stats).
$px = [double]$saved.PillX; $py = [double]$saved.PillY
[Mouse]::SetCursorPos([int]$px, [int]($py + 20)); Start-Sleep -Seconds 1
Shot 'hover-open'
$navX = [int]($px + 280 - 1 - 8 - 20)
[Mouse]::Click($navX, [int]($py + 44)); Start-Sleep -Milliseconds 800
Shot 'hover-commands'
[Mouse]::Click($navX, [int]($py + 68)); Start-Sleep -Milliseconds 800
Shot 'hover-sessions'
[Mouse]::Click($navX, [int]($py + 92)); Start-Sleep -Seconds 2
Shot 'hover-stats'
Check (-not $app.HasExited) 'app keeps running through hovering, clicking and dragging'
[Mouse]::SetCursorPos(5, $wa.Bottom - 5)
Stop-Process -Id $app.Id -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 1
# It comes back where you left it.
$app = Start-Process -FilePath $Exe -ArgumentList @('--no-setup', '--always') -PassThru
Start-Sleep -Seconds 4
Shot 'moved-after-restart'
Stop-Process -Id $app.Id -Force -ErrorAction SilentlyContinue
Remove-ItemProperty -Path $reg -Name Dock, PillX, PillY, PillAnchor -ErrorAction SilentlyContinue

Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
if ($failures.Count) { Write-Host "`n$($failures.Count) check(s) failed"; exit 1 }
Write-Host "`nAll checks passed"
