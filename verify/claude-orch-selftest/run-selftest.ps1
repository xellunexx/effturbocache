param(
    [string]$Engine = 'powershell.exe',
    [switch]$Keep
)
# run-selftest.ps1 - deterministic, zero-token selftest of the AgentOps v5 Claude mirror orchestrator.
# Sandbox: $env:TEMP\cos-<id> with a copy of verify\briefs-v5-selftest\fixtures\ops (MACHINE.json, maps\demo,
# lanes\demo-lane-t1) and its sample brief (<WORK> pointed at the sandbox worktree), gated for real by
# briefs\check-brief-v5.ps1 (CANON) and run through briefs\check-brief-semantic.ps1 by the tick. claude.exe is
# replaced by fake-claude.ps1 (config claude_exe = powershell.exe + prefix args). Workers really launch through
# Win32_Process.Create + claude-worker-host.ps1. The evaluator wrapper (claude-orch-evalcmd.ps1) is tested from a
# sandbox copy of the scripts, because it derives every path from its own location.
# The Antigravity ledger used is a sandbox fixture: the live orchestrator\state.json is never referenced.
# Rule J: no sleeps >= 1 s (50 ms polls with deadlines), no ports. Rule K: every PID this run learns is recorded
# with its start time; the end check and the finally safety net act only on PID + start time matches.
# Worktrees are REAL linked git worktrees of a sandbox repo (the tick binds a launch to git's own identity of the
# worktree). The wrapper is called the way Git Bash / the Claude Bash tool call it: one CommandLineToArgvW-quoted
# command line (Invoke-Proc), never PowerShell 5.1's '&', which splits an argument at an embedded double quote.
# T32-T40 (2026-12-13 fix design v2): argument injection, brief header / DEPLOY guard, runner binding, git identity,
# staged-index launch rule, Invoke-CtNative.
# T41-T44 (2026-12-13 Rig v2.2 parity): Brief v5.1 warm-prefix worker briefs, wrapper codemap + ambush (and the
# launch refusal on an ambush), 3-minute schedule plan / Sonnet evaluator / opt-in evaluator reuse with rotation,
# WAITING (turn ended, no HANDOFF.md, background lane-run live).
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File run-selftest.ps1 [-Engine pwsh] [-Keep]
# Output: one "[Txx] PASS|FAIL" line per case, then "CLAUDE MIRROR SELFTEST engine=.. cases=N failed=M". Exit = failed.
# ASCII only.

$ErrorActionPreference = 'Stop'
$repo     = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$tick     = Join-Path $repo 'scripts\claude-orch-tick.ps1'
$runPs    = Join-Path $repo 'scripts\claude-orch-run.ps1'
$checker  = Join-Path $repo 'briefs\check-brief-v5.ps1'
$fxOps    = Join-Path $repo 'verify\briefs-v5-selftest\fixtures\ops'
$fxBrief  = Join-Path $repo 'verify\briefs-v5-selftest\fixtures\sample-brief.md'
$fake     = Join-Path $PSScriptRoot 'fake-claude.ps1'
$ps51     = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$enc      = New-Object System.Text.UTF8Encoding($false)
$liveOrchTickHash = (Get-FileHash -LiteralPath (Join-Path $repo 'scripts\orch-tick.ps1') -Algorithm SHA256).Hash
$prodCfg  = Get-Content -LiteralPath (Join-Path $repo 'orchestrator\claude-mirror.json') -Raw -Encoding UTF8 | ConvertFrom-Json
. (Join-Path $repo 'scripts\_claude-transport.ps1')   # ConvertTo-CtArgLine (harness launcher); Invoke-CtNative etc. (T40)
$git = @(Get-Command git -CommandType Application -All -ErrorAction SilentlyContinue | Where-Object { $_.Source -match '(?i)\.exe$' } | Select-Object -First 1)
if ($git.Count -eq 0) { throw 'git.exe not found on PATH' }
$git = [string]$git[0].Source

$tempRoot = [System.IO.Path]::GetFullPath($env:TEMP)
$box = Join-Path $tempRoot ('cos-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$ops = Join-Path $box 'ops'
$orch = Join-Path $ops 'orchestrator'
$statePath = Join-Path $orch 'claude-state.json'
$statusOut = Join-Path $orch 'claude-status.md'
$reg = Join-Path $orch 'claude-sessions'
$ctl = Join-Path $box 'ctl'
$projDir = Join-Path $box 'projects'
$work = Join-Path $box 'demo-wt\demo-lane-t1'
$work2 = Join-Path $box 'demo-wt\other-slice'
$agWork = Join-Path $box 'ag-wt\x'
$xWork = Join-Path $box 'demo-wt\fx-claude'     # mirror lane fx-claude (T32-T39)
$xOther = Join-Path $box 'demo-wt\fx-other'     # a linked worktree no mirror session ever launched in
$repoMain = Join-Path $box 'demo-main'          # the sandbox repo every worktree above belongs to
$jn = Join-Path $box 'jn-wt'                    # junction -> demo-wt (alias of a real worktree path, T38e)
$liveRepo = Join-Path $box 'live-repo'
$agState = Join-Path $box 'ag-state.json'
$cfgPath = Join-Path $box 'cfg.json'
$cfgMax1 = Join-Path $box 'cfg-max1.json'
$cfgFast = Join-Path $box 'cfg-fast.json'
$emptyIn = Join-Path $box 'empty-stdin.txt'
$wrapper = Join-Path $ops 'scripts\claude-orch-evalcmd.ps1'   # sandbox copy

$results = New-Object 'System.Collections.Generic.List[object]'
function Add-Result([string]$Id, [bool]$Ok, [string]$Desc, [string]$Detail = '') {
    $results.Add([pscustomobject]@{ Id = $Id; Ok = $Ok; Desc = $Desc; Detail = $Detail })
    $tag = if ($Ok) { 'PASS' } else { 'FAIL' }
    Write-Output "[$Id] $tag $Desc"
    if (-not $Ok -and $Detail) { Write-Output ("       " + ($Detail -replace "`r?`n", "`r`n       ")) }
}

function Invoke-Native([string]$Exe, [string[]]$ArgList) {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $o = @(& $Exe @ArgList 2>&1 | ForEach-Object { [string]$_ })
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    # pwsh 7 (ConciseView) wraps long error messages onto "     | " continuation lines; unwrap so assertions see
    # one message on both engines (5.1 never starts a line with '|'; normal tick lines never do either)
    $text = ($o -join "`n") -replace '\n\s*\| ?', ' '
    return [pscustomobject]@{ Exit = $code; Out = $o; Text = $text }
}

function Invoke-Tick([string[]]$Extra, [string]$Cfg = $cfgPath) {
    return (Invoke-Native $Engine (@('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $tick,
        '-Ops', $ops, '-Config', $Cfg, '-StatePath', $statePath, '-StatusOut', $statusOut) + @($Extra)))
}

function Invoke-Proc([string]$Exe, [string[]]$ArgList) {
    # The way Git Bash and the Claude Bash tool start a Windows program: ONE command line, every element quoted by
    # CommandLineToArgvW rules (ConvertTo-CtArgLine), so each element arrives as exactly one argument. Measured:
    # PowerShell 5.1's '&' splits an element at an embedded double quote, so it cannot test the wrapper's quoting.
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = ConvertTo-CtArgLine @($ArgList)
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    [void]$p.Start()
    $p.StandardInput.Close()
    $oT = $p.StandardOutput.ReadToEndAsync()
    $eT = $p.StandardError.ReadToEndAsync()
    $p.WaitForExit()
    $o = @(@($oT.Result -split "`r?`n") + @($eT.Result -split "`r?`n") | Where-Object { $_ -ne '' })
    $text = ($o -join "`n") -replace '\n\s*\| ?', ' '
    return [pscustomobject]@{ Exit = $p.ExitCode; Out = $o; Text = $text }
}

function Invoke-Wrapper([string[]]$WArgs) {
    return (Invoke-Proc $ps51 (@('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $wrapper) + @($WArgs)))
}

function Invoke-Case([string]$Id, [string]$Desc, [scriptblock]$Body) {
    # One case = one result line, even if its body throws (a new case failing on old code must not abort the run)
    try {
        $res = @(& $Body)
        $res = $res[$res.Count - 1]   # the case's verdict object is its last output
        Add-Result $Id ([bool]$res.Ok) $Desc ([string]$res.Detail)
    } catch {
        Add-Result $Id $false $Desc ('case threw: ' + $_.Exception.Message + "`n" + $_.ScriptStackTrace)
    }
}

function ConvertFrom-SqQuote([string]$S) {
    # Decodes `git rev-parse --sq-quote` output: 'a' 'b c' with ' as '\'' and ! as '\!'
    $out = New-Object 'System.Collections.Generic.List[string]'
    $i = 0; $n = $S.Length
    while ($i -lt $n) {
        while ($i -lt $n -and [char]::IsWhiteSpace($S[$i])) { $i++ }
        if ($i -ge $n) { break }
        $sb = New-Object System.Text.StringBuilder
        while ($i -lt $n -and -not [char]::IsWhiteSpace($S[$i])) {
            if ($S[$i] -eq [char]"'") {
                $j = $S.IndexOf([char]"'", $i + 1)
                if ($j -lt 0) { throw "unterminated quote in sq-quote output: $S" }
                [void]$sb.Append($S.Substring($i + 1, $j - $i - 1)); $i = $j + 1
            } elseif ($S[$i] -eq [char]'\') { [void]$sb.Append($S[$i + 1]); $i += 2 }
            else { [void]$sb.Append($S[$i]); $i++ }
        }
        $out.Add($sb.ToString())
    }
    return ,$out.ToArray()
}

function Test-ArgvIntact([string[]]$ArgList) {
    # Proves the harness launcher itself delivers $ArgList intact (git echoes its argv back, shell-quoted)
    $r = Invoke-Proc $git (@('rev-parse', '--sq-quote') + @($ArgList))
    $got = ConvertFrom-SqQuote (($r.Out -join ' '))
    if ($got.Count -ne @($ArgList).Count) { return $false }
    for ($k = 0; $k -lt $got.Count; $k++) { if ($got[$k] -cne @($ArgList)[$k]) { return $false } }
    return $true
}

function Invoke-Git([string[]]$GArgs) { return (Invoke-Native $git $GArgs) }

function Invoke-Run([string]$Cfg, [string[]]$Extra) {
    return (Invoke-Native $Engine (@('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $runPs,
        '-Ops', $ops, '-Config', $Cfg, '-StatePath', $statePath, '-StatusOut', $statusOut) + @($Extra)))
}

function Wait-For([scriptblock]$Cond, [int]$TimeoutMs = 60000) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        if (& $Cond) { return $true }
        [System.Threading.Thread]::Sleep(50)
    }
    return [bool](& $Cond)
}

function Get-SessionRecord([string]$Sid) {
    $p = Join-Path (Join-Path $reg $Sid) 'session.json'
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    return (Get-Content -LiteralPath $p -Raw | ConvertFrom-Json)
}

function Get-StartTicks([int]$ProcId) {
    if ($ProcId -le 0) { return [long]0 }
    try { return [long](Get-Process -Id $ProcId -ErrorAction Stop).StartTime.ToUniversalTime().Ticks } catch { return [long]0 }
}

# Every process this run learns about, with its start time (Rule K: identity = PID + start time, never PID alone)
$tracked = New-Object 'System.Collections.Generic.List[object]'
function Add-Tracked([string]$Name, [int]$ProcId, [long]$Ticks = 0) {
    if ($ProcId -le 0) { return }
    if ($Ticks -le 0) { $Ticks = Get-StartTicks $ProcId }
    if ($Ticks -le 0) { return }   # already gone
    $tracked.Add([pscustomobject]@{ Name = $Name; Pid = $ProcId; Ticks = $Ticks })
}
function Test-Identity($T) { return ($T.Ticks -gt 0 -and (Get-StartTicks $T.Pid) -eq $T.Ticks) }
function Test-TrackedAlive([int]$ProcId) {
    foreach ($t in $tracked) { if ($t.Pid -eq $ProcId -and (Test-Identity $t)) { return $true } }
    return $false
}

function Set-StageWork([string]$Dir, [string]$Lane = 'demo-lane-t1') {
    $sp = Join-Path $ops "lanes\$Lane\STAGE.json"
    $s = Get-Content -LiteralPath $sp -Raw | ConvertFrom-Json
    $s.work = $Dir
    [System.IO.File]::WriteAllText($sp, ($s | ConvertTo-Json -Depth 12), $enc)
}

function Set-Stage([string]$Lane, [hashtable]$Fields) {
    $sp = Join-Path $ops "lanes\$Lane\STAGE.json"
    $s = Get-Content -LiteralPath $sp -Raw | ConvertFrom-Json
    foreach ($k in $Fields.Keys) {
        if ($null -ne $s.PSObject.Properties[$k]) { $s.$k = $Fields[$k] } else { $s | Add-Member -NotePropertyName $k -NotePropertyValue $Fields[$k] }
    }
    [System.IO.File]::WriteAllText($sp, ($s | ConvertTo-Json -Depth 12), $enc)
}

function Start-Session([string]$Brief, [string]$Prev = '', [string]$Name = 'worker') {
    $a = @('-LaunchWorker', $Brief)
    if ($Prev) { $a += @('-PreviousSessionId', $Prev) }
    $r = Invoke-Tick $a
    $sid = Get-LaunchedId $r
    $wp = 0
    if ($sid) { $wp = Wait-Started $sid "fake $Name"; Track-Session $sid }
    return [pscustomobject]@{ Sid = $sid; R = $r; Pid = $wp }
}

function Complete-Session([string]$Sid, [string]$Msg = 'HANDOFF: DONE') {
    if (-not $Sid) { return $false }
    [System.IO.File]::WriteAllText((Join-Path $ctl "$Sid.release"), $Msg, $enc)
    return (Wait-For { Test-Path -LiteralPath (Join-Path (Join-Path $reg $Sid) 'exit.txt') } 60000)
}

function Start-LaneRun([string]$Lane, [string]$WorkDir, [string]$Tag) {
    # A REAL lane-run.ps1 runner (Win32_Process.Create, registered in <Ops>\lanes\<Lane>\out\pids.txt by lane-run)
    $o = Invoke-Native $ps51 @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $ops 'scripts\lane-run.ps1'),
        '-Ops', $ops, '-Lane', $Lane, '-Work', $WorkDir, '-Command', 'ping -n 120 127.0.0.1 >nul', '-Tag', $Tag)
    $rp = 0
    if ($o.Text -match "RUN STARTED \| tag=$([regex]::Escape($Tag)) \| pid=(\d+)") { $rp = [int]$Matches[1] }
    $rt = Get-StartTicks $rp
    Add-Tracked "lane-run $Tag" $rp $rt
    return [pscustomobject]@{ Pid = $rp; Ticks = $rt; Text = $o.Text }
}

function Stop-TrackedPid([int]$ProcId) {
    # Kills a tracked process tree by identity. Iterates $tracked directly: measured on 5.1, @($tracked) (a
    # List[object]) inside a function throws "Argument types do not match".
    $hit = $false
    foreach ($tt in $tracked) { if ($tt.Pid -eq $ProcId -and (Test-Identity $tt)) { $hit = $true } }
    if ($hit) {
        $prevE = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        $null = & taskkill.exe /PID $ProcId /T /F 2>&1
        $ErrorActionPreference = $prevE
    }
    $null = Wait-For { -not (Test-TrackedAlive $ProcId) } 10000
}

function Set-HiddenFileText([string]$Path, [string]$Text) {
    # git marks a worktree's .git file hidden; File.WriteAllText cannot overwrite a hidden file (access denied)
    $fi = Get-Item -LiteralPath $Path -Force
    $attr = $fi.Attributes
    $fi.Attributes = [System.IO.FileAttributes]::Normal
    try { [System.IO.File]::WriteAllText($Path, $Text, $enc) } finally { (Get-Item -LiteralPath $Path -Force).Attributes = $attr }
}

function Get-LedgerEntry([string]$Sid) {
    $st = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $p = $st.sessions.PSObject.Properties[$Sid]
    if ($null -eq $p) { return $null }
    return $p.Value
}

function Write-AgState([string]$Lane, [string]$Status) {
    $o = [ordered]@{
        schema = 'agentops-orch-state/2'; updated_at = 'fixture'; max_concurrent = 2; ignore_ids = @()
        sessions = [ordered]@{ '11111111-2222-3333-4444-555555555555' = [ordered]@{ lane = $Lane; project_id = 'p'; status = $Status; note = 'fixture' } }
    }
    [System.IO.File]::WriteAllText($agState, ($o | ConvertTo-Json -Depth 6), $enc)
}

function Get-LaunchedId($R) {
    if ($R.Text -match 'LAUNCHED OK \| new_session=([0-9a-f-]{36})') { return $Matches[1] }
    return ''
}

function Wait-Started([string]$Sid, [string]$Name) {
    $f = Join-Path $ctl "$Sid.started"
    if (-not (Wait-For { Test-Path -LiteralPath $f } 60000)) { return 0 }
    $p = 0
    $null = Wait-For { $t = ''; try { $t = [System.IO.File]::ReadAllText($f).Trim() } catch { $t = '' }; [int]::TryParse($t, [ref]$script:startedPid) } 5000
    $p = $script:startedPid
    Add-Tracked $Name $p
    return $p
}
$script:startedPid = 0

function Track-Session([string]$Sid) {
    $rec = Get-SessionRecord $Sid
    if ($rec) { Add-Tracked "host $Sid" ([int]$rec.host_pid) ([long]$rec.host_start_ticks) }
}

function Get-RegCount { return @(Get-ChildItem -LiteralPath $reg -Directory -ErrorAction SilentlyContinue).Count }

function Set-Mtime([string]$Path, [datetime]$Utc) { if ($Path -and (Test-Path -LiteralPath $Path)) { (Get-Item -LiteralPath $Path).LastWriteTimeUtc = $Utc } }

try {
    # ---------- sandbox ----------
    foreach ($d in @($box, $ctl, $projDir, $repoMain, $liveRepo, (Join-Path $box 'nohooks'), (Join-Path $ops 'briefs'), (Join-Path $ops 'scripts'), (Join-Path $ops 'lanes\ag-lane-t1'), $orch)) {
        [void](New-Item -ItemType Directory -Force -Path $d)
    }
    # Sandbox repo + real linked worktrees (git creates the worktree folders). Repo-local config only: fixed
    # identity, no signing, no hooks (core.hooksPath -> an empty folder), so the user's global git setup never leaks in.
    $gitSetup = New-Object 'System.Collections.Generic.List[string]'
    foreach ($ga in @(@('init', '-q', '-b', 'main'), @('config', 'user.name', 'selftest'), @('config', 'user.email', 'selftest@example.invalid'),
                      @('config', 'commit.gpgsign', 'false'), @('config', 'core.autocrlf', 'false'), @('config', 'core.hooksPath', (Join-Path $box 'nohooks')))) {
        $g = Invoke-Git (@('-C', $repoMain) + $ga); if ($g.Exit -ne 0) { $gitSetup.Add("git $($ga -join ' '): $($g.Text)") }
    }
    [System.IO.File]::WriteAllText((Join-Path $repoMain 'README.md'), "demo`r`n", $enc)
    foreach ($ga in @(@('add', 'README.md'), @('commit', '-q', '-m', 'init'))) {
        $g = Invoke-Git (@('-C', $repoMain) + $ga); if ($g.Exit -ne 0) { $gitSetup.Add("git $($ga -join ' '): $($g.Text)") }
    }
    foreach ($wt in @(@($work, 'demo-lane-t1'), @($work2, 'other-slice'), @($agWork, 'ag-x'), @($xWork, 'fx-claude'), @($xOther, 'fx-other'))) {
        $g = Invoke-Git @('-C', $repoMain, 'worktree', 'add', '-q', '-b', $wt[1], $wt[0])
        if ($g.Exit -ne 0 -or -not (Test-Path -LiteralPath (Join-Path $wt[0] '.git'))) { $gitSetup.Add("worktree add $($wt[0]): $($g.Text)") }
    }
    if ($gitSetup.Count -gt 0) { throw ('sandbox git fixture failed: ' + ($gitSetup -join ' | ')) }
    [System.IO.File]::WriteAllText($emptyIn, '', $enc)
    Copy-Item -Path (Join-Path $fxOps '*') -Destination $ops -Recurse -Force
    # the sandbox project's live checkout is the sandbox repo (wrapper codemap/ambush tie work to it by git common dir)
    $envDemo = Join-Path $ops 'maps\demo\env.json'
    [System.IO.File]::WriteAllText($envDemo, (([System.IO.File]::ReadAllText($envDemo) -replace '"liveCheckout":\s*"[^"]*"', ('"liveCheckout": ' + (ConvertTo-Json $repoMain))).Replace("`r`n", "`n")), $enc)
    # ...and is re-staged like a real profile change: every STAGE.json records the new env.json sha (CANON's drift check)
    $envSha = (Get-FileHash -LiteralPath $envDemo -Algorithm SHA256).Hash.ToLowerInvariant()
    foreach ($sjf in @(Get-ChildItem -LiteralPath (Join-Path $ops 'lanes') -Recurse -Filter 'STAGE.json' -ErrorAction SilentlyContinue)) {
        $sjo = Get-Content -LiteralPath $sjf.FullName -Raw | ConvertFrom-Json
        if ($null -ne $sjo.PSObject.Properties['env'] -and $null -ne $sjo.env.PSObject.Properties['envjson_sha256']) {
            $sjo.env.envjson_sha256 = $envSha
            [System.IO.File]::WriteAllText($sjf.FullName, ($sjo | ConvertTo-Json -Depth 12), $enc)
        }
    }
    Set-StageWork $work
    [System.IO.File]::WriteAllText((Join-Path $ops 'lanes\ag-lane-t1\STAGE.json'),
        (([ordered]@{ schema = 'agentops-stage/1'; lane = 'ag-lane-t1'; project = 'demo'; work = $agWork }) | ConvertTo-Json), $enc)
    Write-AgState 'ag-lane-t1' 'RUNNING'
    $agHashBefore = (Get-FileHash -LiteralPath $agState -Algorithm SHA256).Hash
    $env:FAKE_CLAUDE_PROJECTS = $projDir   # inherited by fake evaluators started by claude-orch-run.ps1
    $env:FAKE_CLAUDE_CTL = $ctl

    # Evaluator section = the PRODUCTION one (permission mode, allow/deny lists), only the timeout is shortened
    $ev = [ordered]@{}
    foreach ($p in $prodCfg.evaluator.PSObject.Properties) { $ev[$p.Name] = $p.Value }
    $ev['timeout_minutes'] = 1
    $ev['prompt_file'] = (Join-Path $repo 'orchestrator\claude-orch-prompt.md')
    $cfg = [ordered]@{
        schema = 'agentops-claude-mirror/1'
        claude_exe = $ps51
        claude_prefix_args = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $fake)
        projects_dir = $projDir
        antigravity_state = $agState
        require_worktree = $true
        max_concurrent = 2
        tick_timeout_minutes = 5
        interactive_quiet_minutes = 10
        model_aliases = [ordered]@{ pro = 'claude-opus-5-5' }
        worker = [ordered]@{
            model = 'claude-opus-5-5'
            permission_args = @('--permission-mode', 'auto', '--permission-prompts', 'none')
            max_budget_usd = 0
            extra_args = @()
            env = [ordered]@{ FAKE_CLAUDE_PROJECTS = $projDir; FAKE_CLAUDE_CTL = $ctl }
        }
        evaluator = $ev
    }
    [System.IO.File]::WriteAllText($cfgPath, ($cfg | ConvertTo-Json -Depth 8), $enc)
    $cfg.max_concurrent = 1
    [System.IO.File]::WriteAllText($cfgMax1, ($cfg | ConvertTo-Json -Depth 8), $enc)
    $cfg.max_concurrent = 2
    $ev['timeout_minutes'] = 0.05   # 3 s: evaluator timeout path
    [System.IO.File]::WriteAllText($cfgFast, ($cfg | ConvertTo-Json -Depth 8), $enc)
    $ev['timeout_minutes'] = 1

    # Sandbox copy of the mirror scripts + gates for the wrapper (it derives Ops from its own location)
    foreach ($f in @('_claude-transport.ps1', 'claude-orch-tick.ps1', 'claude-orch-evalcmd.ps1', 'claude-worker-host.ps1', 'lane-run.ps1', '_lane-common.ps1', 'gen-codemap.mjs', 'check-test-ambush.ps1')) {
        Copy-Item -LiteralPath (Join-Path $repo "scripts\$f") -Destination (Join-Path $ops 'scripts') -Force
    }
    Copy-Item -Path (Join-Path $repo 'briefs\check-brief-*.ps1') -Destination (Join-Path $ops 'briefs') -Force
    Copy-Item -LiteralPath (Join-Path $repo 'briefs\WORKER-PREFIX-v5.md') -Destination (Join-Path $ops 'briefs') -Force   # v5.1: CANON emits it at byte 0
    Copy-Item -Path (Join-Path $repo 'briefs\SHELL-*.md') -Destination (Join-Path $ops 'briefs') -Force
    Copy-Item -LiteralPath $cfgPath -Destination (Join-Path $orch 'claude-mirror.json') -Force

    # real CANON gate emits the worker brief (same as the 22-case v5 selftest 'ok' case)
    $brief = Join-Path $ops 'briefs\demo-brief.md'
    # The CANON fixture says "Read-only: every other file in `<WORK>`". The semantic gate's A5 overlap check
    # (check-brief-semantic.ps1 ~:155-166) also tokenizes the template's "(`<WORK>`-relative ...)" boilerplate on
    # the Write line, so that phrasing is refused as a Write/Read-only conflict. Real gated briefs list read-only
    # files explicitly (e.g. isport-site-redesign-t2); the sandbox brief does the same, so BOTH real gates pass.
    # <WORK> points at the sandbox worktree: the tick refuses a brief whose <WORK> differs from STAGE.json work.
    $bt = [System.IO.File]::ReadAllText($fxBrief, $enc)
    $bt = $bt -replace '(?m)^- \*\*Read-only:\*\* every other file in `<WORK>`', '- **Read-only:** `src/index.js`, `test/helpers.mjs`'
    $bt = $bt.Replace('`<WORK>=D:\synthetic\demo-wt\demo-lane-t1`', '`<WORK>=' + $work + '`')
    [System.IO.File]::WriteAllText($brief, $bt, $enc)
    # forward-slash path: the form the evaluator uses (Bash-tool allow rules, measured 2026-12-13)
    $c = Invoke-Native $ps51 @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $checker, $brief.Replace('\', '/'), '-Ops', $ops)
    $workerBrief = Join-Path $ops 'briefs\demo-brief.worker.md'
    Add-Result 'T00' (($c.Exit -eq 0) -and (Test-Path -LiteralPath $workerBrief) -and ($bt.Contains('<WORK>=' + $work))) 'fixture brief (<WORK>=sandbox worktree, forward-slash path) passes the real CANON gate and emits demo-brief.worker.md' $c.Text
    if (-not (Test-Path -LiteralPath $workerBrief)) { throw 'cannot continue without a CANON OK worker brief' }

    # ---------- T01 empty tick ----------
    $r = Invoke-Tick @()
    $st = if (Test-Path -LiteralPath $statePath) { Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json } else { $null }
    Add-Result 'T01' (($r.Exit -eq 0) -and ($r.Text -match 'ORCH TICK OK \| time=.+ \| running=0 \| needs_eval=0 \| paused=0') -and $st -and ($st.schema -eq 'agentops-orch-state/2')) 'empty tick: ORCH TICK OK 0/0/0 and ledger schema agentops-orch-state/2' $r.Text

    # ---------- T02 CANON refusal -> nothing launched ----------
    $bad = Join-Path $ops 'briefs\demo-bad.worker.md'
    $txt = [System.IO.File]::ReadAllText($workerBrief, $enc)
    [System.IO.File]::WriteAllText($bad, ($txt -replace '(?m)^## 2\.', '## 9.'), $enc)
    $r = Invoke-Tick @('-LaunchWorker', $bad)
    Add-Result 'T02' (($r.Exit -ne 0) -and ($r.Text -match 'CANON v5 FAIL') -and ((Get-RegCount) -eq 0)) 'tampered brief: CANON v5 FAIL, no session registered or launched' $r.Text

    # ---------- T03 live-checkout refusal ----------
    Set-StageWork $liveRepo
    $r = Invoke-Tick @('-LaunchWorker', $workerBrief)
    Set-StageWork $work
    Add-Result 'T03' (($r.Exit -ne 0) -and ($r.Text -match 'not a feature worktree') -and ((Get-RegCount) -eq 0)) 'STAGE work outside a worktree: LAUNCH REFUSED (never a live checkout)' $r.Text

    # ---------- T20 '..' segment refused before normalization can hide it ----------
    Set-StageWork ((Join-Path $box 'demo-wt') + '\..\live-repo')
    $r = Invoke-Tick @('-LaunchWorker', $workerBrief)
    Set-StageWork $work
    Add-Result 'T20' (($r.Exit -ne 0) -and ($r.Text -match "contains a '\.\.' segment") -and ((Get-RegCount) -eq 0)) "STAGE work 'x-wt\..\live-repo': LAUNCH REFUSED ('..' segment), nothing launched" $r.Text

    # ---------- T21 brief <WORK> must equal STAGE.json work ----------
    Set-StageWork $work2
    $r = Invoke-Tick @('-LaunchWorker', $workerBrief)
    Set-StageWork $work
    Add-Result 'T21' (($r.Exit -ne 0) -and ($r.Text -match '(?s)brief <WORK>=.+?!=\s*STAGE\.json\s+work') -and ((Get-RegCount) -eq 0)) 'STAGE work is another valid worktree than the brief <WORK>: LAUNCH REFUSED (paths bound)' $r.Text

    # ---------- T22 -gemini namespace refused before the gates run ----------
    $gem = Join-Path $ops 'briefs\demo-gemini.worker.md'
    [System.IO.File]::WriteAllText($gem, ($txt -replace '(?m)^(# BRIEF v5 \| )[^|\r\n]+', '${1}demo-lane-gemini '), $enc)
    $r = Invoke-Tick @('-LaunchWorker', $gem)
    Add-Result 'T22' (($r.Exit -ne 0) -and ($r.Text -match 'Antigravity \(-gemini\) namespace') -and ($r.Text -notmatch 'CANON') -and ((Get-RegCount) -eq 0)) 'brief for a -gemini lane: LAUNCH REFUSED before CANON/SEMANTIC, nothing launched' $r.Text

    # ---------- T04 Antigravity claims refused (by worktree, then by lane) ----------
    Set-StageWork $work 'ag-lane-t1'   # Antigravity's RUNNING lane claims the mirror's worktree
    $r1 = Invoke-Tick @('-LaunchWorker', $workerBrief)
    Set-StageWork $agWork 'ag-lane-t1'
    Write-AgState 'demo-lane-t1' 'PAUSED_HUMAN'
    $r2 = Invoke-Tick @('-LaunchWorker', $workerBrief)
    Write-AgState 'ag-lane-t1' 'RUNNING'
    Add-Result 'T04' (($r1.Exit -ne 0) -and ($r1.Text -match 'held by the Antigravity orchestrator') -and ($r2.Exit -ne 0) -and ($r2.Text -match 'held by the Antigravity orchestrator') -and ((Get-RegCount) -eq 0)) 'worktree or lane held by Antigravity (RUNNING / PAUSED_HUMAN): LAUNCH REFUSED' ($r1.Text + "`n" + $r2.Text)

    # ---------- T05 launch OK (STAGE work in forward slashes) -> RUNNING, flags as configured ----------
    Set-StageWork $work.Replace('\', '/')
    $r = Invoke-Tick @('-LaunchWorker', $workerBrief)
    $sidA = Get-LaunchedId $r
    $fakeA = if ($sidA) { Wait-Started $sidA "fake worker A" } else { 0 }
    if ($sidA) { Track-Session $sidA }
    $recA = if ($sidA) { Get-SessionRecord $sidA } else { $null }
    $argvA = if ($fakeA) { [System.IO.File]::ReadAllText((Join-Path $ctl "$sidA.argv.txt")) -split "`n" } else { @() }
    $flagsOk = ($argvA -contains '-p') -and ($argvA -contains $sidA) -and ($argvA -contains 'claude-opus-5-5') -and ($argvA -contains '--permission-prompts') -and ($argvA -contains 'auto') -and ($argvA -contains 'json')
    $wjA = Join-Path (Join-Path $reg $sidA) 'worker.json'
    $wjOk = (Wait-For { Test-Path -LiteralPath $wjA } 10000) -and ((Get-Content -LiteralPath $wjA -Raw | ConvertFrom-Json).note -eq 'job=kill-on-close')
    $t = Invoke-Tick @()
    Add-Result 'T05' ($fakeA -and $recA -and ($recA.host_pid -gt 0) -and $flagsOk -and $wjOk -and ($recA.work -eq $work) -and ($t.Text -match "RUNNING    $sidA \| lane=demo-lane-t1 .*held=host pid") -and ($t.Text -match 'running=1')) 'gated launch (forward-slash STAGE work, normalized): LAUNCHED OK via WMI host, worker in kill-on-close job, opus + auto flags, RUNNING' ($r.Text + "`n" + $t.Text + "`nargv: " + ($argvA -join ' '))

    # ---------- T06 same lane twice / T07 max_concurrent ----------
    $r = Invoke-Tick @('-LaunchWorker', $workerBrief)
    Add-Result 'T06' (($r.Exit -ne 0) -and ($r.Text -match 'already RUNNING on lane demo-lane-t1')) 'second launch on a lane with a RUNNING worker: LAUNCH REFUSED' $r.Text
    $r = Invoke-Tick @('-LaunchWorker', $workerBrief) $cfgMax1
    Add-Result 'T07' (($r.Exit -ne 0) -and ($r.Text -match 'max_concurrent=1')) 'max_concurrent=1 with one worker RUNNING: LAUNCH REFUSED' $r.Text

    # ---------- T23 hand-off from a RUNNING previous session refused, nothing launched ----------
    $nBefore = Get-RegCount
    $r = Invoke-Tick @('-LaunchWorker', $workerBrief, '-PreviousSessionId', $sidA)
    $recA = Get-SessionRecord $sidA
    Add-Result 'T23' (($r.Exit -ne 0) -and ($r.Text -match "previous session $sidA is RUNNING") -and ((Get-RegCount) -eq $nBefore) -and (-not $recA.archived)) '-PreviousSessionId of a RUNNING worker: LAUNCH REFUSED before launch, previous stays tracked' $r.Text

    # ---------- T08 cannot archive a RUNNING worker ----------
    $r = Invoke-Tick @('-CloseSession', $sidA)
    $recA = Get-SessionRecord $sidA
    Add-Result 'T08' (($r.Exit -ne 0) -and ($r.Text -match 'is RUNNING') -and (-not $recA.archived)) 'CloseSession on a RUNNING worker refused (no orphan)' $r.Text

    # ---------- T09 finished turn -> NEEDS_EVAL with last message ----------
    [System.IO.File]::WriteAllText((Join-Path $ctl "$sidA.release"), 'HANDOFF: DONE (fake worker A)', $enc)
    $exitA = Join-Path (Join-Path $reg $sidA) 'exit.txt'
    $done = Wait-For { Test-Path -LiteralPath $exitA } 60000
    $t = Invoke-Tick @()
    $lastA = Join-Path (Join-Path $reg $sidA) 'last-message.md'
    $lastTxt = if (Test-Path -LiteralPath $lastA) { [System.IO.File]::ReadAllText($lastA) } else { '' }
    Add-Result 'T09' ($done -and ($t.Text -match "NEEDS_EVAL $sidA \| lane=demo-lane-t1") -and ($t.Text -match 'result=success/is_error=False/exit=0') -and ($lastTxt -match 'HANDOFF: DONE \(fake worker A\)') -and ($lastTxt -match 'source: result.json')) 'finished turn: NEEDS_EVAL, result=success, last-message.md holds the final message' ($t.Text + "`n" + $lastTxt)

    # ---------- T24 an idle (not closed) mirror session still holds its lane ----------
    $nBefore = Get-RegCount
    $r = Invoke-Tick @('-LaunchWorker', $workerBrief)
    Add-Result 'T24' (($r.Exit -ne 0) -and ($r.Text -match "held by mirror session $sidA \(NEEDS_EVAL\)") -and ((Get-RegCount) -eq $nBefore)) 'launch on a lane whose mirror session is NEEDS_EVAL (no hand-off): LAUNCH REFUSED' $r.Text

    # ---------- T10 pause is stable; a resume holds it (still PAUSED_HUMAN); its reply re-awakens it ----------
    $r = Invoke-Tick @('-MarkPaused', $sidA, '-PauseReason', 'Need Xel: A or B?')
    $t1 = Invoke-Tick @()
    $t2 = Invoke-Tick @()
    $recA = Get-SessionRecord $sidA
    $now = (Get-Date).ToUniversalTime()
    foreach ($f in @($recA.stdout, $recA.stderr, $recA.exit_file)) { Set-Mtime $f $now.AddMinutes(-30) }
    $trA = @(Get-ChildItem -Path (Join-Path $projDir "*\$sidA.jsonl"))[0].FullName
    [System.IO.File]::AppendAllText($trA, '{"type":"user","message":{"role":"user","content":"Xel: A"}}' + "`n", $enc)
    [System.IO.File]::AppendAllText($trA, '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"HANDOFF: DONE after Xel chose A"}]}}' + "`n", $enc)
    Set-Mtime $trA $now
    $t3 = Invoke-Tick @()
    $st3 = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    Set-Mtime $trA $now.AddMinutes(-20)   # resume ended 20 min ago (> interactive_quiet_minutes=10)
    $t4 = Invoke-Tick @()
    $lastTxt = if (Test-Path -LiteralPath $lastA) { [System.IO.File]::ReadAllText($lastA) } else { '' }
    $ok10 = ($r.Text -match "PAUSED OK \| session=$sidA") -and ($t1.Text -match "PAUSED     $sidA") -and ($t2.Text -match "PAUSED     $sidA") -and ($t2.Text -match 'needs_eval=0') `
        -and ($t3.Text -match "RUNNING    $sidA .*held=resumed") -and ($st3.sessions.$sidA.status -eq 'PAUSED_HUMAN') `
        -and ($t4.Text -match "NEEDS_EVAL $sidA .*result=resumed/") -and ($lastTxt -match 'source: transcript \(resumed') -and ($lastTxt -match 'HANDOFF: DONE after Xel chose A')
    Add-Result 'T10' $ok10 'PAUSED stays paused; a resumed transcript holds it RUNNING without leaving PAUSED_HUMAN; its newest reply (not the stale result.json) is evaluated' ($r.Text + "`n" + $t1.Text + "`n" + $t2.Text + "`n" + $t3.Text + "`nledger=" + $st3.sessions.$sidA.status + "`n" + $t4.Text + "`n" + $lastTxt)

    # ---------- T11 next turn hands off: previous archived + CLOSED handed-off ----------
    Set-StageWork $work
    $r = Invoke-Tick @('-LaunchWorker', $workerBrief.Replace('\', '/'), '-PreviousSessionId', $sidA)   # evaluator form
    $sidB = Get-LaunchedId $r
    $fakeB = if ($sidB) { Wait-Started $sidB "fake worker B" } else { 0 }
    if ($sidB) { Track-Session $sidB }
    $st = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    $ledA = $st.sessions.$sidA
    $recA = Get-SessionRecord $sidA
    $t = Invoke-Tick @()
    Add-Result 'T11' ($fakeB -and ($r.Text -match "previous_archived=$sidA") -and ($ledA.status -eq 'CLOSED') -and ($ledA.close_tag -eq 'handed-off') -and ($ledA.next_id -eq $sidB) -and $recA.archived -and ($t.Text -match "RUNNING    $sidB") -and ($t.Text -notmatch $sidA)) 'LaunchWorker (forward-slash path) -PreviousSessionId: new RUNNING, previous archived + CLOSED handed-off with next_id' ($r.Text + "`n" + $t.Text)

    # ---------- T12 Rule K stop kills our host tree AND the lane's lane-run runners ----------
    $recB = Get-SessionRecord $sidB
    $hostB = [int]$recB.host_pid
    # a REAL lane-run.ps1 runner for this lane, started while worker B runs (lane-run registers it in pids.txt)
    $lr12 = Start-LaneRun 'demo-lane-t1' $work 't12run'
    $r = Invoke-Tick @('-StopSession', $sidB)
    $dead = Wait-For { (-not (Test-TrackedAlive $hostB)) -and (-not (Test-TrackedAlive $fakeB)) -and (-not (Test-TrackedAlive $lr12.Pid)) } 10000
    $t = Invoke-Tick @()
    Add-Result 'T12' (($lr12.Pid -gt 0) -and ($r.Text -match "STOPPED OK \| session=$sidB \| pid=$hostB") -and ($r.Text -match "PROCESSES: 3 stopped \(host $hostB, worker $fakeB, lane-run t12run $($lr12.Pid)\) \| 0 left running \(0\)") -and $dead -and ($t.Text -match "NEEDS_EVAL $sidB")) 'StopSession: host tree AND the real lane-run.ps1 runner it registered in pids.txt killed by identity; measured PROCESSES line; session -> NEEDS_EVAL' ($lr12.Text + "`n" + $r.Text + "`n" + $t.Text)
    $r = Invoke-Tick @('-StopSession', $sidB)
    Add-Result 'T13' (($r.Exit -eq 0) -and ($r.Text -match 'STOP NOOP')) 'StopSession on a finished session: STOP NOOP' $r.Text

    # ---------- T14 close -> gone from the list ----------
    $r = Invoke-Tick @('-CloseSession', $sidB, '-CloseTag', 'closed-done')
    $t = Invoke-Tick @()
    Add-Result 'T14' (($r.Text -match "CLOSED OK \| session=$sidB \| tag=closed-done") -and ($t.Text -match 'running=0 \| needs_eval=0 \| paused=0')) 'CloseSession: archived, next tick 0/0/0' ($r.Text + "`n" + $t.Text)

    # ---------- T25 host killed alone -> its worker dies with it (kill-on-close job) ----------
    $r = Invoke-Tick @('-LaunchWorker', $workerBrief)
    $sidD = Get-LaunchedId $r
    $fakeD = if ($sidD) { Wait-Started $sidD "fake worker D" } else { 0 }
    if ($sidD) { Track-Session $sidD }
    $recD = if ($sidD) { Get-SessionRecord $sidD } else { $null }
    $wjD = if ($sidD) { Join-Path (Join-Path $reg $sidD) 'worker.json' } else { '' }
    $null = Wait-For { Test-Path -LiteralPath $wjD } 10000
    $hostD = if ($recD) { [int]$recD.host_pid } else { 0 }
    if ($hostD -gt 0) { Stop-Process -Id $hostD -Force }   # NOT a tree kill: only the host process
    $deadD = Wait-For { (-not (Test-TrackedAlive $hostD)) -and (-not (Test-TrackedAlive $fakeD)) } 10000
    $r2 = Invoke-Tick @('-CloseSession', $sidD, '-CloseTag', 'closed-test')
    Add-Result 'T25' ($fakeD -and ($hostD -gt 0) -and $deadD -and ($r2.Text -match 'CLOSED OK')) 'host process killed alone (no /T): the OS kills its worker via the kill-on-close job; no orphan' ($r.Text + "`n" + $r2.Text)

    # ---------- T15 transcript fallback + T16 run.ps1 dry run ----------
    $r = Invoke-Tick @('-LaunchWorker', $workerBrief)
    $sidC = Get-LaunchedId $r
    $fakeC = if ($sidC) { Wait-Started $sidC "fake worker C" } else { 0 }
    if ($sidC) { Track-Session $sidC }
    if ($fakeC) { [System.IO.File]::WriteAllText((Join-Path $ctl "$sidC.release"), 'NORESULT:HANDOFF: PARTIAL (from transcript)', $enc) }
    $doneC = $fakeC -and (Wait-For { Test-Path -LiteralPath (Join-Path (Join-Path $reg $sidC) 'exit.txt') } 60000)
    $t = Invoke-Tick @()
    $lastC = Join-Path (Join-Path $reg $sidC) 'last-message.md'
    $lastTxt = if (Test-Path -LiteralPath $lastC) { [System.IO.File]::ReadAllText($lastC) } else { '' }
    Add-Result 'T15' ($doneC -and ($t.Text -match "NEEDS_EVAL $sidC") -and ($lastTxt -match 'source: transcript') -and ($lastTxt -match 'HANDOFF: PARTIAL \(from transcript\)')) 'result JSON without "result": last message recovered from the transcript' ($t.Text + "`n" + $lastTxt)

    $o = Invoke-Run $cfgPath @('-DryRun')
    Add-Result 'T16' (($o.Exit -eq 0) -and ($o.Text -match 'CLAUDE ORCH RUN DRYRUN \| needs_eval=1') -and ($o.Text -match '-p --session-id [0-9a-f-]{36} --output-format json --model claude-sonnet-5-5') -and ($o.Text -match '--permission-mode dontAsk') -and ($o.Text -match '--max-budget-usd 3') -and ($o.Text -match '"Bash\(powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File scripts/claude-orch-evalcmd\.ps1 \*\)"') -and ($o.Text -match '--disallowedTools(\s+(?!--)\S+)*\s+Edit\(lanes/\*-claude/out/\*\*\)(\s|$)') -and ($o.Text -notmatch 'git -C') -and ($o.Text -notmatch '--add-dir')) 'claude-orch-run -DryRun (production evaluator section): dontAsk, budget, wrapper-only allow rule, out\ deny rule, no git -C, no --add-dir' $o.Text

    # ---------- T26 evaluator timeout: killed through the safe taskkill helper, measured ----------
    $o = Invoke-Run $cfgFast @()
    $evId = if ($o.Text -match 'evaluator=([0-9a-f-]{36})') { $Matches[1] } else { '' }
    $evPid = 0
    if ($evId -and (Test-Path -LiteralPath (Join-Path $ctl "$evId.started"))) { $evPid = [int]([System.IO.File]::ReadAllText((Join-Path $ctl "$evId.started")).Trim()) }
    Add-Result 'T26' (($o.Exit -eq 1) -and ($o.Text -match 'exit=killed') -and ($o.Text -match 'PROCESSES: 1 stopped \(claude\.exe evaluator pid \d+ \(timeout 0\.05m\)\) \| 0 left running \(0\)') -and ($evPid -gt 0) -and (-not (Get-Process -Id $evPid -ErrorAction SilentlyContinue))) 'evaluator past timeout_minutes: taskkill /T (stderr-safe), exit 1, measured PROCESSES line, evaluator dead' $o.Text

    # ---------- T27 run.ps1 dies mid-evaluation -> its evaluator dies too (kill-on-close job) ----------
    $known = @(Get-ChildItem -LiteralPath $ctl -Filter '*.started' | ForEach-Object { $_.Name })
    $runArgs = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $runPs + '" -Ops "' + $ops + '" -Config "' + $cfgPath + '" -StatePath "' + $statePath + '" -StatusOut "' + $statusOut + '"'
    $rp2 = Start-Process -FilePath $ps51 -ArgumentList $runArgs -RedirectStandardOutput (Join-Path $box 'run-killed.out') -RedirectStandardError (Join-Path $box 'run-killed.err') -WindowStyle Hidden -PassThru
    Add-Tracked 'claude-orch-run (T27)' $rp2.Id
    $newStarted = $null
    $null = Wait-For { $script:ns = @(Get-ChildItem -LiteralPath $ctl -Filter '*.started' | Where-Object { $known -notcontains $_.Name }); $script:ns.Count -gt 0 } 60000
    $evPid2 = 0
    if ($script:ns.Count -gt 0) {
        $null = Wait-For { $tx = ''; try { $tx = [System.IO.File]::ReadAllText($script:ns[0].FullName).Trim() } catch { $tx = '' }; [int]::TryParse($tx, [ref]$script:startedPid) } 5000
        $evPid2 = $script:startedPid
        Add-Tracked 'fake evaluator (T27)' $evPid2
    }
    $runWasAlive = Test-TrackedAlive $rp2.Id
    if ($runWasAlive) { Stop-Process -Id $rp2.Id -Force }   # NOT a tree kill
    $deadEv = ($evPid2 -gt 0) -and (Wait-For { -not (Test-TrackedAlive $evPid2) } 10000)
    Add-Result 'T27' ($runWasAlive -and $deadEv) 'claude-orch-run.ps1 killed alone mid-evaluation: the OS kills its evaluator via the kill-on-close job (no untracked evaluator)' "run alive before kill=$runWasAlive evaluator pid=$evPid2 dead=$deadEv"

    $r = Invoke-Tick @('-CloseSession', $sidC)
    $o = Invoke-Run $cfgPath @()
    $logOk = @(Get-ChildItem -LiteralPath (Join-Path $orch 'claude-orch-runs') -Filter '*.log' -ErrorAction SilentlyContinue).Count -ge 1
    Add-Result 'T17' (($o.Exit -eq 0) -and ($o.Text -match 'CLAUDE ORCH RUN OK \| needs_eval=0 \| evaluator=none') -and ($o.Text -match 'PROCESSES: 0 stopped \(none\) \| 0 left running \(0\)') -and $logOk) 'claude-orch-run with nothing to evaluate: no evaluator, measured PROCESSES line, run log written' $o.Text

    # ---------- T28-T31 evaluator wrapper: fixed surface ----------
    $w1 = Invoke-Wrapper @('-Action', 'tick', '-Config', 'C:/x.json')
    $w2 = Invoke-Wrapper @('-Action', 'stop', '-Session', '11111111-2222-3333-4444-555555555555', '-StatePath', 'C:/x.json')
    $w3 = Invoke-Wrapper @('-Action', 'gate-canon', '-Brief', ($ops + '/briefs/demo-brief.md').Replace('\', '/'), '-EmitWorkerPath', 'C:/x.md')
    $w4 = Invoke-Wrapper @('-Action', 'tick', '-Ops', 'C:/')
    $bindOk = $true
    foreach ($w in @($w1, $w2, $w3, $w4)) { if ($w.Exit -eq 0 -or $w.Text -notmatch 'parameter') { $bindOk = $false } ; if ($w.Text -cmatch 'ORCH TICK OK|CANON OK|STOPPED OK|STOP NOOP') { $bindOk = $false } }
    Add-Result 'T28' $bindOk 'wrapper: -Config / -StatePath / -EmitWorkerPath / -Ops are not parameters (binding error, nothing runs)' ($w1.Text + "`n" + $w2.Text + "`n" + $w3.Text + "`n" + $w4.Text)

    $p1 = Invoke-Wrapper @('-Action', 'launch', '-Brief', $workerBrief.Replace('\', '/'))
    $p2 = Invoke-Wrapper @('-Action', 'gate-canon', '-Brief', 'C:/Windows/win.ini')
    $p3 = Invoke-Wrapper @('-Action', 'gate-canon', '-Brief', ($ops + '/briefs/../briefs/demo-brief.md').Replace('\', '/'))
    $p4 = Invoke-Wrapper @('-Action', 'gate-semantic', '-Brief', ($ops + '/briefs/x-gemini-brief.worker.md').Replace('\', '/'))
    $pathOk = ($p1.Exit -eq 2) -and ($p1.Text -match 'mirror lanes end in -claude') -and ($p2.Exit -eq 2) -and ($p2.Text -match 'must be in') -and ($p3.Exit -eq 2) -and ($p3.Text -match 'must not contain \.\.') -and ($p4.Exit -eq 2)
    Add-Result 'T29' $pathOk 'wrapper: briefs outside <Ops>\briefs, with .., or not named <lane>-claude-brief*.md are refused' ($p1.Text + "`n" + $p2.Text + "`n" + $p3.Text + "`n" + $p4.Text)

    $dep = Join-Path $ops 'briefs\x-claude-brief.worker.md'
    [System.IO.File]::WriteAllText($dep, ($txt -replace '(?m)^# BRIEF v5 \| [^|\r\n]+ \| turn (\d+) \| [A-Z]+', '# BRIEF v5 | x-claude | turn $1 | DEPLOY'), $enc)
    $mis = Join-Path $ops 'briefs\y-claude-brief.worker.md'
    [System.IO.File]::WriteAllText($mis, $txt, $enc)   # header lane demo-lane-t1 != file lane y-claude
    $nBefore = Get-RegCount
    $d1 = Invoke-Wrapper @('-Action', 'launch', '-Brief', $dep.Replace('\', '/'))
    $d2 = Invoke-Wrapper @('-Action', 'launch', '-Brief', $mis.Replace('\', '/'))
    Add-Result 'T30' (($d1.Exit -eq 2) -and ($d1.Text -match 'DEPLOY briefs are never auto-launched') -and ($d2.Exit -eq 2) -and ($d2.Text -match "header lane 'demo-lane-t1' != file name lane 'y-claude'") -and ((Get-RegCount) -eq $nBefore)) 'wrapper: DEPLOY brief and header/file-name lane mismatch refused, nothing launched' ($d1.Text + "`n" + $d2.Text)

    $k1 = Invoke-Wrapper @('-Action', 'tick')
    $k2 = Invoke-Wrapper @('-Action', 'pause', '-Session', 'not-a-uuid', '-Reason', 'x')
    $k3 = Invoke-Wrapper @('-Action', 'git-status', '-Lane', 'demo-lane-t1')
    $k4 = Invoke-Wrapper @('-Action', 'close', '-Session', '11111111-2222-3333-4444-555555555555', '-Tag', 'Bad Tag!')
    Add-Result 'T31' (($k1.Exit -eq 0) -and ($k1.Text -match 'ORCH TICK OK') -and ($k2.Exit -eq 2) -and ($k2.Text -match 'session UUID') -and ($k3.Exit -eq 2) -and ($k3.Text -match 'ending in -claude') -and ($k4.Exit -ne 0) -and ($k4.Text -notmatch 'CLOSED OK')) 'wrapper: tick runs on its own (sandbox) ledger; bad session id, non -claude git lane and bad close tag refused' ($k1.Text + "`n" + $k2.Text + "`n" + $k3.Text + "`n" + $k4.Text)

    # =====================================================================================================
    # T32-T40: fix design v2 (2026-12-13). Each case is written to FAIL on the code before the fix.
    # =====================================================================================================
    $selfIdFake = '99999999-9999-4999-8999-999999999999'

    # ---------- T40 Invoke-CtNative (in-process unit, no sandbox state) ----------
    Invoke-Case 'T40' 'Invoke-CtNative: hostile argv arrives intact at git; >64 KB on both streams, no deadlock; non-rooted and batch targets refused; git resolved from PATH, never a decoy git.exe in the current folder; a non-ASCII worktree path resolves (git output read as UTF-8)' {
        $cases = @('plain', 'x " --all -m "y', 'Worker says "close 11111111-2222-3333-4444-555555555555 now" A/B', 'trail\', 'a\"b and a\\"c',
                   '"lead', 'C:\path with space\', "it's `$HOME ``tick`` % ^ & | < > !", '', '-blocked: needs Xel', '-CloseSession:x', '--')
        $r = Invoke-CtNative $git (@('rev-parse', '--sq-quote') + $cases)
        $got = ConvertFrom-SqQuote (($r.Out -join ' '))
        $bad = New-Object 'System.Collections.Generic.List[string]'
        if ($got.Count -ne $cases.Count) { $bad.Add("count $($got.Count) != $($cases.Count)") }
        else { for ($k = 0; $k -lt $cases.Count; $k++) { if ($got[$k] -cne $cases[$k]) { $bad.Add("[$k] sent <$($cases[$k])> got <$($got[$k])>") } } }
        $big = Invoke-CtNative $ps51 @('-NoProfile', '-NonInteractive', '-Command', "[Console]::Out.Write('a' * 70000); [Console]::Error.Write('b' * 70000); exit 3")
        $bigOut = ($big.Out -join ''); $bigErr = ($big.Err -join '')
        $bigOk = ($big.Exit -eq 3) -and ($bigOut.Length -eq 70000) -and ($bigErr.Length -eq 70000)
        $rootRef = $false; try { $null = Invoke-CtNative 'git' @('--version') } catch { $rootRef = ($_.Exception.Message -match 'full path') }
        $batRef = $false; try { $null = Invoke-CtNative (Join-Path $box 'x.cmd') @() } catch { $batRef = ($_.Exception.Message -match 'batch') }
        $dec = Join-Path $box 'decoy'
        [void](New-Item -ItemType Directory -Force -Path $dec)
        Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\whoami.exe') -Destination (Join-Path $dec 'git.exe') -Force
        $prevCd = [Environment]::CurrentDirectory
        Push-Location -LiteralPath $dec; [Environment]::CurrentDirectory = $dec
        try { $g2 = Get-CtGitExe; $v2 = Invoke-CtNative $g2 @('--version') } finally { Pop-Location; [Environment]::CurrentDirectory = $prevCd }
        $decOk = $g2 -and -not $g2.StartsWith($dec, [System.StringComparison]::OrdinalIgnoreCase) -and (($v2.Out -join ' ') -match '^git version')
        # git output is UTF-8: a linked worktree with a Cyrillic name resolves to itself (cp866 decoding refused it)
        $naName = 'fx-' + [string][char]0x0442 + [char]0x0435 + [char]0x0441 + [char]0x0442
        $naWt = Join-Path $box "demo-wt\$naName"
        $na = Invoke-Git @('-C', $repoMain, 'worktree', 'add', '-q', '-b', 'na-branch', $naWt)
        $naId = Resolve-CtWorkIdentity $naWt
        $naOk = ($na.Exit -eq 0) -and (-not $naId.Why) -and ((Get-CtNormPath $naId.Toplevel) -eq (Get-CtNormPath $naWt))
        return [pscustomobject]@{ Ok = (($bad.Count -eq 0) -and $bigOk -and $rootRef -and $batRef -and $decOk -and $naOk)
            Detail = "argv: $($bad -join '; ') | big exit=$($big.Exit) out=$($bigOut.Length) err=$($bigErr.Length) | rootRef=$rootRef batRef=$batRef | git=$g2 -> $($v2.Out -join ' ') | non-ASCII worktree: add exit=$($na.Exit) why='$($naId.Why)'" }
    }

    # ---------- fixture for T32-T39: mirror lane fx-claude in a real linked worktree; idle sessions SX and S2 ----------
    $fxLaneDir = Join-Path $ops 'lanes\fx-claude'
    [void](New-Item -ItemType Directory -Force -Path $fxLaneDir)
    $stTxt = [System.IO.File]::ReadAllText((Join-Path $ops 'lanes\demo-lane-t1\STAGE.json'), $enc)
    [System.IO.File]::WriteAllText((Join-Path $fxLaneDir 'STAGE.json'), $stTxt.Replace('demo-lane-t1', 'fx-claude'), $enc)
    Copy-Item -LiteralPath (Join-Path $ops 'lanes\demo-lane-t1\STAGE.md') -Destination $fxLaneDir -Force
    Set-Stage 'fx-claude' @{ work = $xWork }
    $fxSrc = Join-Path $ops 'briefs\fx-claude-brief.md'
    [System.IO.File]::WriteAllText($fxSrc, $bt.Replace('demo-lane-t1', 'fx-claude'), $enc)
    $c = Invoke-Native $ps51 @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $checker, $fxSrc, '-Ops', $ops)
    $fxWorker = Join-Path $ops 'briefs\fx-claude-brief.worker.md'
    $fxOk = ($c.Exit -eq 0) -and (Test-Path -LiteralPath $fxWorker)
    Add-Result 'FX0' $fxOk 'fixture: lane fx-claude (real linked worktree) brief passes the real CANON gate' $c.Text
    $sx = ''; $s2 = ''; $sxR = $null; $script:s6 = ''
    if ($fxOk) {
        $sxR = Start-Session $fxWorker '' 'worker SX'; $sx = $sxR.Sid
        $null = Complete-Session $sx 'HANDOFF: DONE (SX)'
    }
    Set-StageWork $work
    $s2R = Start-Session $workerBrief '' 'worker S2'; $s2 = $s2R.Sid
    $null = Complete-Session $s2 'HANDOFF: DONE (S2)'
    $t = Invoke-Tick @()
    Add-Result 'FX1' ([bool]$sx -and [bool]$s2 -and ($t.Text -match "NEEDS_EVAL $sx") -and ($t.Text -match "NEEDS_EVAL $s2")) 'fixture: mirror sessions SX (fx-claude) and S2 (demo-lane-t1) launched, finished, NEEDS_EVAL' ("$(if ($sxR) { $sxR.R.Text })`n$($s2R.R.Text)`n$($t.Text)")

    # ---------- T32 commit-message injection ----------
    Invoke-Case 'T32' 'wrapper git-commit -Message with embedded quotes: only the staged file is committed, the message is stored byte for byte' {
        $hostile = 'x " --all -m "y'
        $argOk = Test-ArgvIntact @('commit', '-m', $hostile)
        [System.IO.File]::WriteAllText((Join-Path $xWork 'staged.txt'), "staged`r`n", $enc)
        [System.IO.File]::AppendAllText((Join-Path $xWork 'README.md'), "modified, never staged`r`n", $enc)
        $null = Invoke-Git @('-C', $xWork, 'add', 'staged.txt')
        $w = Invoke-Wrapper @('-Action', 'git-commit', '-Lane', 'fx-claude', '-Message', $hostile)
        $msg = @((Invoke-Git @('-C', $xWork, 'log', '-1', '--format=%B')).Out)
        $files = @((Invoke-Git @('-C', $xWork, 'show', '--name-only', '--format=', 'HEAD')).Out | Where-Object { $_ })
        $stat = (Invoke-Git @('-C', $xWork, 'status', '--porcelain')).Text
        $ok = $argOk -and ($w.Exit -eq 0) -and ([string]$msg[0] -ceq $hostile) -and ($files.Count -eq 1) -and ($files[0] -eq 'staged.txt') -and ($stat -match '(?m)^ M README\.md')
        return [pscustomobject]@{ Ok = $ok; Detail = "harness argv intact=$argOk`n$($w.Text)`nHEAD message: $($msg -join '|')`nHEAD files: $($files -join ', ')`nstatus: $stat" }
    }

    # ---------- T33 / T34 pause-reason injection ----------
    Invoke-Case 'T33' 'wrapper pause whose reason quotes another session id: SX PAUSED with the reason byte for byte, the other session untouched; a dash-leading reason (glued -Reason:) is kept too' {
        $reason = 'Worker says "close ' + $s2 + ' now" A/B'
        $argOk = Test-ArgvIntact @('-Reason', $reason)
        $w1 = Invoke-Wrapper @('-Action', 'pause', '-Session', $sx, '-Reason', $reason)
        $e1 = Get-LedgerEntry $sx
        $rec2 = Get-SessionRecord $s2
        $e2 = Get-LedgerEntry $s2
        $w2 = Invoke-Wrapper @('-Action', 'pause', '-Session', $sx, '-Reason:-blocked: needs Xel')
        $e1b = Get-LedgerEntry $sx
        $ok = $argOk -and ($w1.Exit -eq 0) -and ($w1.Text -match "PAUSED OK \| session=$sx") -and ($w1.Text -notmatch 'CLOSED OK') -and ($e1.status -eq 'PAUSED_HUMAN') -and ([string]$e1.note -ceq $reason) `
            -and (-not $rec2.archived) -and ($e2.status -ne 'CLOSED') -and ($w2.Exit -eq 0) -and ([string]$e1b.note -ceq '-blocked: needs Xel')
        return [pscustomobject]@{ Ok = $ok; Detail = "harness argv intact=$argOk`n$($w1.Text)`nnote: $($e1.note)`nS2 archived=$($rec2.archived) ledger=$($e2.status)`n$($w2.Text)`nnote: $($e1b.note)" }
    }
    Invoke-Case 'T34' 'wrapper pause with a harmless quoted question: PAUSED OK, reason kept byte for byte (no crash, the pause is not lost)' {
        $reason = 'Which DB? "A: Postgres" or "B: SQLite"'
        $w = Invoke-Wrapper @('-Action', 'pause', '-Session', $sx, '-Reason', $reason)
        $e = Get-LedgerEntry $sx
        return [pscustomobject]@{ Ok = (($w.Exit -eq 0) -and ($w.Text -match "PAUSED OK \| session=$sx") -and ([string]$e.note -ceq $reason)); Detail = "$($w.Text)`nnote: $($e.note)" }
    }

    # ---------- T35 stray positional token ----------
    Invoke-Case 'T35' 'tick with a stray positional token (the id of an idle session): binding error, nothing closed or archived; a bad or newline-ended close tag (tick, past the wrapper) and a newline-ended session id are refused on a REAL idle session' {
        $before = (Get-LedgerEntry $s2 | ConvertTo-Json -Depth 5 -Compress)
        $r = Invoke-Tick @($s2)
        $after = (Get-LedgerEntry $s2 | ConvertTo-Json -Depth 5 -Compress)
        $rec = Get-SessionRecord $s2
        # whitespace stripped before matching: the 5.1 error view wraps the message at the console width mid-word
        $okPos = ($r.Exit -ne 0) -and ($r.Text -notmatch 'CLOSED OK') -and (($r.Text -replace '\s', '') -match 'positionalparameter') -and (-not $rec.archived) -and ($before -eq $after)
        $b1 = Invoke-Tick @("-CloseSession:$s2", '-CloseTag:Bad!')
        $b2 = Invoke-Tick @("-CloseSession:$s2", "-CloseTag:closed-done`n")
        $b3 = Invoke-Wrapper @('-Action', 'close', '-Session', "$s2`n")
        $b4 = Invoke-Wrapper @('-Action', 'close', '-Session', $s2, '-Tag', "closed-done`n")
        $rec2 = Get-SessionRecord $s2
        $okTag = ($b1.Exit -ne 0) -and ($b1.Text -match 'CloseTag') -and ($b2.Exit -ne 0) -and ($b2.Text -match 'CloseTag') -and ($b3.Exit -eq 2) -and ($b3.Text -match 'session UUID') -and ($b4.Exit -ne 0) -and ($b4.Text -notmatch 'CLOSED OK') -and (-not $rec2.archived)
        return [pscustomobject]@{ Ok = ($okPos -and $okTag); Detail = "$($r.Text)`narchived=$($rec.archived)`nbefore=$before`nafter=$after`ntag Bad!: $($b1.Text)`ntag LF: $($b2.Text)`nwrapper id LF: $($b3.Text)`nwrapper tag LF: $($b4.Text)`narchived after tag cases=$($rec2.archived)" }
    }
    if ($s2) { $null = Invoke-Tick @('-CloseSession', $s2, '-CloseTag', 'closed-test') }   # frees demo-lane-t1 for T37

    # ---------- T36 one header reader + wider DEPLOY guard, wrapper AND tick ----------
    Invoke-Case 'T36' 'brief header / DEPLOY guard in the wrapper AND the tick (evaluator): 3 headers, an HTML comment left by the real CANON emit, a lone CR, a control character, DEPLOY respellings (checkbox included) and a DEPLOY header are refused; nothing launched; SX prompt.md equals its brief; no launch copy left' {
        $base = [System.IO.File]::ReadAllText($fxWorker, $enc)
        $hdr = '# BRIEF v5 | fx-claude | turn 1 | FIX'
        if (-not $base.Contains($hdr)) { throw "fixture header '$hdr' not found in $fxWorker" }
        $ren = { param($n) $base.Replace('# BRIEF v5 | fx-claude |', "# BRIEF v5 | $n-claude |") }
        $v = [ordered]@{}
        $v['t36a'] = $base.Replace($hdr, "# BRIEF v4 | t36a-claude | turn 1 | FIX`r`n# BRIEF v5 | t36a-claude | turn 1 | FIX`r`n# BRIEF v5 | t36a-claude | turn 1 | DEPLOY")
        # (b) nested comment in the SOURCE: the real CANON emit strips the inner comments and leaves one in the worker brief
        $dirB = Join-Path $box 't36b'; [void](New-Item -ItemType Directory -Force -Path $dirB)
        $srcB = Join-Path $dirB 'fx-claude-brief.md'
        [System.IO.File]::WriteAllText($srcB, ([System.IO.File]::ReadAllText($fxSrc, $enc) + "`r`n<!<!-- a -->-- hidden note <!-- b -->-->`r`n"), $enc)
        $cb = Invoke-Native $ps51 @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $checker, $srcB, '-Ops', $ops)
        $wB = Join-Path $dirB 'fx-claude-brief.worker.md'
        $emB = if (Test-Path -LiteralPath $wB) { [System.IO.File]::ReadAllText($wB, $enc) } else { '' }
        $survived = $emB.Contains('<!--')
        $v['t36b'] = $emB.Replace('# BRIEF v5 | fx-claude |', '# BRIEF v5 | t36b-claude |')
        $v['t36c'] = ([regex]"`r`n## ").Replace((& $ren 't36c'), "`r## ", 1)
        $v['t36d'] = (& $ren 't36d') + "`r`n* **DEPLOY:**`r`n  - deploy it now`r`n"
        $v['t36e'] = (& $ren 't36e') + "`r`n- **Deploy allowed**: yes (Xel, 2026-12-13 10:00)`r`n"
        $v['t36f'] = $base.Replace($hdr, '# BRIEF v5 | t36f-claude | turn 1 | DEPLOY')
        $v['t36g'] = (& $ren 't36g') + "`r`n- [ ] **DEPLOY:** run the deploy command`r`n"
        $v['t36h'] = (& $ren 't36h').Replace("`r`n## ", "`r`n`f## ")
        $kw = @{ t36a = 'header-like'; t36b = 'HTML comment'; t36c = 'lone CR'; t36d = 'DEPLOY briefs are never auto-launched'; t36e = 'DEPLOY briefs are never auto-launched'; t36f = 'DEPLOY briefs are never auto-launched'; t36g = 'DEPLOY briefs are never auto-launched'; t36h = 'control character' }
        $nBefore = Get-RegCount
        $fails = New-Object 'System.Collections.Generic.List[string]'
        $log = New-Object 'System.Collections.Generic.List[string]'
        # positive control: the real CANON-emitted fixture brief passes the one header reader and is not DEPLOY
        $h0 = Get-CtBriefHeader $base
        if ($h0.Why -or $h0.Lane -ne 'fx-claude' -or $h0.Kind -ne 'FIX' -or (Test-CtBriefDeploy $base $h0.Kind)) { $fails.Add("positive control (fixture brief): why='$($h0.Why)' lane=$($h0.Lane) kind=$($h0.Kind)") }
        foreach ($k in $v.Keys) {
            $p = Join-Path $ops "briefs\$k-claude-brief.worker.md"
            [System.IO.File]::WriteAllText($p, $v[$k], $enc)
            $w = Invoke-Wrapper @('-Action', 'launch', '-Brief', $p.Replace('\', '/'))
            $log.Add("wrapper $k : $($w.Text)")
            if (-not (($w.Exit -eq 2) -and ($w.Text -match 'EVALCMD REFUSED') -and ($w.Text -match [regex]::Escape($kw[$k])))) { $fails.Add("wrapper $k") }
            $env:AGENTOPS_ORCH_SELF_ID = $selfIdFake
            try { $tk = Invoke-Tick @('-LaunchWorker', $p) } finally { Remove-Item Env:\AGENTOPS_ORCH_SELF_ID -ErrorAction SilentlyContinue }
            $log.Add("tick $k : $($tk.Text)")
            if (-not (($tk.Exit -ne 0) -and ($tk.Text -match 'LAUNCH REFUSED') -and ($tk.Text -match [regex]::Escape($kw[$k])))) { $fails.Add("tick $k") }
        }
        $nAfter = Get-RegCount
        $recX = Get-SessionRecord $sx
        $promptSame = [bool]$recX -and ((Get-FileHash -LiteralPath $recX.prompt -Algorithm SHA256).Hash -eq (Get-FileHash -LiteralPath $fxWorker -Algorithm SHA256).Hash)
        $leftovers = @(Get-ChildItem -LiteralPath (Join-Path $orch 'claude-launch') -ErrorAction SilentlyContinue).Count
        $ok = ($fails.Count -eq 0) -and $survived -and ($nAfter -eq $nBefore) -and $promptSame -and ($leftovers -eq 0)
        return [pscustomobject]@{ Ok = $ok; Detail = "failed: $($fails -join ', ') | comment survived the CANON emit=$survived (CANON: $($cb.Text)) | registry $nBefore -> $nAfter | prompt = checked bytes: $promptSame | claude-launch leftovers=$leftovers`n$($log -join "`n")" }
    }

    # ---------- T37 runners bound to their own command line and to the session ----------
    Invoke-Case 'T37' 'StopSession kills only THIS session''s runners: real lane-run runners of another lane and of a prefix lane, and a non-lane-run process listed in pids.txt, survive; an archived session that shares the lane is refused and its successor''s runner survives' {
        Set-StageWork $work
        $l3 = Start-Session $workerBrief '' 'worker S3'
        $s3 = $l3.Sid
        if (-not $s3) { throw "S3 launch failed: $($l3.R.Text)" }
        $h3 = [int](Get-SessionRecord $s3).host_pid
        $da = Start-LaneRun 'ag-lane-t1' $agWork 't37a'
        $db = Start-LaneRun 'demo-lane-t1x' $work2 't37b'
        $pp = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\PING.EXE') -ArgumentList '-n 120 127.0.0.1' -WindowStyle Hidden -PassThru
        $dcTicks = Get-StartTicks $pp.Id
        Add-Tracked 'decoy ping t37c' $pp.Id $dcTicks
        # (e2) a powershell whose command line carries '-File "a|b"' (PS 5.1 GetFileName threw on it: stop and tick crashed)
        $pe = Start-Process -FilePath $ps51 -ArgumentList '-NoProfile -NonInteractive -Command Start-Sleep 120; # -File "a|b"' -WindowStyle Hidden -PassThru
        $deTicks = Get-StartTicks $pe.Id
        Add-Tracked 'decoy crafted t37e' $pe.Id $deTicks
        $stamp = Get-Date -Format 'yyyy-MM-dd HH:mm'
        [System.IO.File]::AppendAllText((Join-Path $ops 'lanes\demo-lane-t1\out\pids.txt'),
            "$($da.Pid)`t$($da.Ticks)`tdecoy-a`t$stamp`r`n$($db.Pid)`t$($db.Ticks)`tdecoy-b`t$stamp`r`n$($pp.Id)`t$dcTicks`tdecoy-c`t$stamp`r`n$($pe.Id)`t$deTicks`tdecoy-e`t$stamp`r`n$($pe.Id)`t$deTicks`tdecoy-e`t$stamp`r`n", $enc)
        $r = Invoke-Tick @('-StopSession', $s3)
        $aliveA = Test-TrackedAlive $da.Pid; $aliveB = Test-TrackedAlive $db.Pid; $aliveC = Test-TrackedAlive $pp.Id; $aliveE = Test-TrackedAlive $pe.Id
        $okA = ($da.Pid -gt 0) -and ($db.Pid -gt 0) -and ($r.Text -match "STOPPED OK \| session=$s3") -and ($r.Text -match "PROCESSES: 2 stopped \(host $h3, worker $($l3.Pid)\) \| 0 left running \(0\)") -and $aliveA -and $aliveB -and $aliveC -and $aliveE
        foreach ($x in @($da.Pid, $db.Pid, $pp.Id, $pe.Id)) { Stop-TrackedPid $x }
        $null = Invoke-Tick @('-CloseSession', $s3, '-CloseTag', 'closed-test')
        # (d) archived S4 shares the lane with RUNNING S5: stopping S4 must not touch S5's runner
        $l4 = Start-Session $workerBrief '' 'worker S4'; $s4 = $l4.Sid
        $null = Complete-Session $s4 'HANDOFF: DONE (S4)'
        # (e) a real runner of this lane started after S4 ended and before S5 launched belongs to neither session
        $pre = Start-LaneRun 'demo-lane-t1' $work 't37pre'
        $l5 = Start-Session $workerBrief $s4 'worker S5'; $s5 = $l5.Sid
        $d5 = Start-LaneRun 'demo-lane-t1' $work 't37d'
        $r4 = Invoke-Tick @('-StopSession', $s4)
        $alive5 = Test-TrackedAlive $d5.Pid
        $r5 = Invoke-Tick @('-StopSession', $s5)
        $dead5 = Wait-For { -not (Test-TrackedAlive $d5.Pid) } 10000
        $alivePre = Test-TrackedAlive $pre.Pid
        Stop-TrackedPid $pre.Pid
        # (f) the stop killed S5's host (no exit.txt ever comes): its window must end at the stop. A runner started
        # afterwards on the lane is not S5's, and a second stop leaves it alone (an open window killed it)
        $ended5 = [long](Get-SessionRecord $s5).ended_ticks
        $post = Start-LaneRun 'demo-lane-t1' $work 't37post'
        $r5b = Invoke-Tick @('-StopSession', $s5)
        $alivePost = Test-TrackedAlive $post.Pid
        Stop-TrackedPid $post.Pid
        $null = Invoke-Tick @('-CloseSession', $s5, '-CloseTag', 'closed-test')
        $okD = [bool]$s4 -and [bool]$s5 -and ($pre.Pid -gt 0) -and ($r4.Exit -ne 0) -and ($r4.Text -match "STOP REFUSED \| session=$s4") -and ($r4.Text -match 'archived') -and ($r4.Text -match 'PROCESSES: 0 stopped \(none\) \| 0 left running \(0\)') -and $alive5 `
            -and ($r5.Text -match "STOPPED OK \| session=$s5") -and ($r5.Text -match "PROCESSES: 3 stopped \(host \d+, worker \d+, lane-run t37d $($d5.Pid)\) \| 0 left running \(0\)") -and $dead5 -and $alivePre
        $okF = ($ended5 -gt 0) -and ($post.Pid -gt 0) -and ($r5b.Text -match "STOP NOOP \| session=$s5") -and $alivePost
        return [pscustomobject]@{ Ok = ($okA -and $okD -and $okF); Detail = "foreign: alive a/b/c/e=$aliveA/$aliveB/$aliveC/$aliveE`n$($da.Text)`n$($db.Text)`n$($r.Text)`n(d) S5 runner alive after stop S4=$alive5, dead after stop S5=$dead5; (e) pre-launch runner alive after stop S5=$alivePre`n$($r4.Text)`n$($r5.Text)`n(f) ended_ticks=$ended5 post-stop runner alive after 2nd stop=$alivePost`n$($r5b.Text)" }
    }

    # ---------- T38 git bound to the launched worktree's git identity ----------
    Invoke-Case 'T38' 'git runs only in the repository a mirror worker was launched in: no session, STAGE moved, Antigravity claim, subfolder, \\?\ and junction aliases, rewritten .git file, live worker or runner are all refused (git time and launch); forward-slash STAGE work allowed' {
        $fails = New-Object 'System.Collections.Generic.List[string]'
        $log = New-Object 'System.Collections.Generic.List[string]'
        $chk = {
            param([string]$Name, $R, [string]$Kw)
            $log.Add("$Name : $($R.Text)")
            if (-not (($R.Exit -eq 2) -and ($R.Text -match 'EVALCMD REFUSED') -and ($R.Text -match $Kw) -and ($R.Text -notmatch '--- git '))) { $fails.Add($Name) }
        }
        $gs = { param($Lane) Invoke-Wrapper @('-Action', 'git-status', '-Lane', $Lane) }
        # (a) a -claude lane that has no mirror session at all
        $fyDir = Join-Path $ops 'lanes\fy-claude'; [void](New-Item -ItemType Directory -Force -Path $fyDir)
        [System.IO.File]::WriteAllText((Join-Path $fyDir 'STAGE.json'), (([ordered]@{ schema = 'agentops-stage/1'; lane = 'fy-claude'; project = 'demo'; work = $xOther }) | ConvertTo-Json), $enc)
        & $chk 'a-no-session' (& $gs 'fy-claude') 'no open mirror session'
        # (b) STAGE.json work moved to another valid worktree after the launch
        Set-Stage 'fx-claude' @{ work = $xOther }
        & $chk 'b-moved' (& $gs 'fx-claude') 'changed since launch'
        # (c) Antigravity now claims the session's worktree
        Set-Stage 'fx-claude' @{ work = $xWork }
        Set-Stage 'ag-lane-t1' @{ work = $xWork }
        & $chk 'c-ag-claim' (& $gs 'fx-claude') 'Antigravity'
        Set-Stage 'ag-lane-t1' @{ work = $agWork }
        # (d) a subfolder of the worktree (git would walk up to its root)
        $sub = Join-Path $xWork 'sub'; [void](New-Item -ItemType Directory -Force -Path $sub)
        Set-Stage 'fx-claude' @{ work = $sub }
        & $chk 'd-subfolder' (& $gs 'fx-claude') 'not the top'
        # (e) aliases of the real worktree path: a \\?\ prefix and a junction
        Set-Stage 'fx-claude' @{ work = ('\\?\' + $xWork) }
        & $chk 'e-prefix' (& $gs 'fx-claude') 'plain drive path'
        $jnOk = $true
        try { [void](New-Item -ItemType Junction -Path $jn -Target (Join-Path $box 'demo-wt')) } catch { $jnOk = $false; $log.Add("junction: $($_.Exception.Message)") }
        if ($jnOk) {
            Set-Stage 'fx-claude' @{ work = (Join-Path $jn 'fx-claude') }
            & $chk 'e-junction' (& $gs 'fx-claude') 'not the top|changed since launch'
        } else { $fails.Add('e-junction (junction not created)') }
        # (f) the worktree's .git file rewritten to another worktree's git dir
        Set-Stage 'fx-claude' @{ work = $xWork }
        $dotGit = Join-Path $xWork '.git'
        $origGit = [System.IO.File]::ReadAllText($dotGit)
        Set-HiddenFileText $dotGit (([System.IO.File]::ReadAllText((Join-Path $xOther '.git'))).Trim() + "`n")
        try { & $chk 'f-gitfile' (& $gs 'fx-claude') 'changed since launch|not the top' } finally { Set-HiddenFileText $dotGit $origGit }
        # launch time: an Antigravity-claimed worktree's subfolder and the two aliases are refused before anything launches
        $nBefore = Get-RegCount
        $agSub = Join-Path $agWork 'sub'; [void](New-Item -ItemType Directory -Force -Path $agSub)
        foreach ($pair in @(@('L-agsub', $agSub, 'not the top'), @('L-prefix', ('\\?\' + $xWork), 'plain drive path'), @('L-junction', (Join-Path $jn 'fx-claude'), 'not the top|inside the ops|held by'))) {
            if ($pair[0] -eq 'L-junction' -and -not $jnOk) { continue }
            Set-Stage 'fx-claude' @{ work = $pair[1] }
            $lr = Invoke-Tick @('-LaunchWorker', $fxWorker)
            $log.Add("$($pair[0]) : $($lr.Text)")
            if (-not (($lr.Exit -ne 0) -and ($lr.Text -match 'LAUNCH REFUSED') -and ($lr.Text -match $pair[2]))) { $fails.Add($pair[0]) }
        }
        if ((Get-RegCount) -ne $nBefore) { $fails.Add('a launch-time refusal launched something') }
        Set-Stage 'fx-claude' @{ work = $xWork }
        # (g) live worker, then live runner of an idle session: commit refused; idle and no runner: allowed
        [System.IO.File]::WriteAllText((Join-Path $xWork 'g1.txt'), "g1`r`n", $enc)
        $null = Invoke-Git @('-C', $xWork, 'add', 'g1.txt')
        # hand-off into the same worktree (its staged file is allowed, D7), end to end the evaluator's way: the
        # wrapper's launch action with AGENTOPS_ORCH_SELF_ID set (header + DEPLOY guards run in wrapper and tick)
        $env:AGENTOPS_ORCH_SELF_ID = $selfIdFake
        try { $wl = Invoke-Wrapper @('-Action', 'launch', '-Brief', $fxWorker.Replace('\', '/'), '-Previous', $sx) } finally { Remove-Item Env:\AGENTOPS_ORCH_SELF_ID -ErrorAction SilentlyContinue }
        $l6 = [pscustomobject]@{ Sid = (Get-LaunchedId $wl); R = $wl; Pid = 0 }
        if ($l6.Sid) { $l6.Pid = Wait-Started $l6.Sid 'fake worker S6'; Track-Session $l6.Sid }
        $script:s6 = $l6.Sid
        $rec6 = if ($l6.Sid) { Get-SessionRecord $l6.Sid } else { $null }
        $log.Add("g-handoff (wrapper launch) : $($wl.Text)")
        if ($rec6 -and -not (($rec6.git_dir -match 'worktrees[\\/]fx-claude$') -and (@($rec6.staged_at_launch) -contains 'g1.txt'))) { $fails.Add('g-handoff record (git_dir / staged_at_launch)'); $log.Add("record: git_dir=$($rec6.git_dir) staged=$(@($rec6.staged_at_launch) -join ',')") }
        if (-not $l6.Sid) { $fails.Add('g-handoff launch') }
        else {
            & $chk 'g-running' (Invoke-Wrapper @('-Action', 'git-commit', '-Lane', 'fx-claude', '-Message', 'g1')) 'is live'
            $g6 = Start-LaneRun 'fx-claude' $xWork 't38g'
            $null = Complete-Session $l6.Sid 'HANDOFF: DONE (S6)'
            & $chk 'g-runner' (Invoke-Wrapper @('-Action', 'git-commit', '-Lane', 'fx-claude', '-Message', 'g1')) 'is live'
            Stop-TrackedPid $g6.Pid
            $wc = Invoke-Wrapper @('-Action', 'git-commit', '-Lane', 'fx-claude', '-Message', 'g1')
            $log.Add("g-allowed : $($wc.Text)")
            if ($wc.Exit -ne 0) { $fails.Add('g-allowed (idle, no runner: the commit must run)') }
        }
        # positive control: STAGE work written with forward slashes is the same worktree
        Set-Stage 'fx-claude' @{ work = $xWork.Replace('\', '/') }
        $ws = & $gs 'fx-claude'
        $log.Add("positive : $($ws.Text)")
        if (-not (($ws.Exit -eq 0) -and ($ws.Text -match '--- git status'))) { $fails.Add('positive forward-slash git-status') }
        Set-Stage 'fx-claude' @{ work = $xWork }
        return [pscustomobject]@{ Ok = ($fails.Count -eq 0); Detail = "failed: $($fails -join ', ')`n$($log -join "`n")" }
    }

    # ---------- T39 D7: no first launch into a worktree that already has staged work ----------
    Invoke-Case 'T39' 'launch into a worktree whose index already has staged files (not a hand-off from that worktree''s own session): LAUNCH REFUSED, nothing launched; the CLOSED session of that worktree cannot be used as -PreviousSessionId to get past it' {
        if ($script:s6) { $null = Invoke-Tick @('-CloseSession', $script:s6, '-CloseTag', 'closed-test') }
        [System.IO.File]::WriteAllText((Join-Path $xWork 'd7.txt'), "d7`r`n", $enc)
        $null = Invoke-Git @('-C', $xWork, 'add', 'd7.txt')
        $nBefore = Get-RegCount
        $done = { param($Sid, $Label) if ($Sid) { $null = Wait-Started $Sid $Label; Track-Session $Sid; $null = Complete-Session $Sid "HANDOFF: DONE ($Label)"; $null = Invoke-Tick @('-CloseSession', $Sid, '-CloseTag', 'closed-test') } }
        $r = Invoke-Tick @('-LaunchWorker', $fxWorker)
        $sid = Get-LaunchedId $r
        & $done $sid 'fake worker T39'   # old code launched it: finish and close it so Rule K and later cases stay clean
        # the closed S6 was launched in this same worktree: as -PreviousSessionId it must not reopen D7's hand-off exemption
        $ra = Invoke-Tick @('-LaunchWorker', $fxWorker, '-PreviousSessionId', $script:s6)
        $sidA = Get-LaunchedId $ra
        & $done $sidA 'fake worker T39 archived-previous'
        $null = Invoke-Git @('-C', $xWork, 'reset', '-q')
        $ok = ($r.Exit -ne 0) -and ($r.Text -match 'LAUNCH REFUSED') -and ($r.Text -match 'staged') -and (-not $sid) `
            -and [bool]$script:s6 -and ($ra.Exit -ne 0) -and ($ra.Text -match 'LAUNCH REFUSED') -and ($ra.Text -match 'closed or handed off') -and (-not $sidA) -and ((Get-RegCount) -eq $nBefore)
        return [pscustomobject]@{ Ok = $ok; Detail = "$($r.Text)`narchived previous: $($ra.Text)" }
    }

    # ---------- T41 Brief v5.1 warm-prefix worker briefs ----------
    Invoke-Case 'T41' 'Brief v5.1 warm prefix: CANON (repo and the wrapper''s sandbox copy) writes the prefix at byte 0 of the .worker.md; the one header reader parses it (Prefix=v5.1); a session launched from it keeps the BRIEF header as summary and lane | turn | kind as title; a moved, doubled or not-first prefix header is refused' {
        $fails = New-Object 'System.Collections.Generic.List[string]'
        $pfx1 = ([System.IO.File]::ReadAllLines((Join-Path $repo 'briefs\WORKER-PREFIX-v5.md')))[0]
        if ($pfx1 -cne '# AGENTOPS WORKER v5.1 -- STATIC WARM PREFIX') { $fails.Add("prefix first line is '$pfx1'") }
        $wc = Invoke-Wrapper @('-Action', 'gate-canon', '-Brief', ($ops + '/briefs/fx-claude-brief.md').Replace('\', '/'))
        if ($wc.Exit -ne 0 -or $wc.Text -notmatch 'CANON OK' -or $wc.Text -notmatch 'prefix=v5\.1') { $fails.Add("wrapper gate-canon: exit $($wc.Exit) $($wc.Text)") }
        foreach ($wb in @($workerBrief, $fxWorker)) {
            $tx = [System.IO.File]::ReadAllText($wb, $enc)
            if (-not ($tx.StartsWith($pfx1 + "`r`n") -or $tx.StartsWith($pfx1 + "`n"))) { $fails.Add("$(Split-Path -Leaf $wb) does not start with the prefix line") }
            $h = Get-CtBriefHeader $tx
            if ($h.Why -or $h.Prefix -ne 'v5.1' -or -not $h.Lane -or $h.Kind -ne 'FIX') { $fails.Add("$(Split-Path -Leaf $wb) header: why='$($h.Why)' prefix=$($h.Prefix) lane=$($h.Lane) kind=$($h.Kind)") }
            if (Test-CtBriefDeploy $tx $h.Kind) { $fails.Add("$(Split-Path -Leaf $wb): the warm prefix trips the DEPLOY guard") }
        }
        $tx = [System.IO.File]::ReadAllText($workerBrief, $enc)
        $hdrLine = ([regex]::Match($tx, '(?m)^# BRIEF v5 \|[^\r\n]*')).Value
        $body = $tx.Substring($pfx1.Length).TrimStart("`r", "`n")
        foreach ($v in @(@('moved', $body.Replace($hdrLine, $hdrLine + "`r`n" + $pfx1)), @('doubled', ($pfx1 + "`r`n" + $tx)), @('not-first', ("intro`r`n" + $tx)))) {
            $hv = Get-CtBriefHeader $v[1]
            if (-not $hv.Why -or $hv.Why -notmatch 'AGENTOPS WORKER') { $fails.Add("$($v[0]) prefix header not refused (why='$($hv.Why)')") }
        }
        $rec = Get-SessionRecord $s2   # S2 was launched by the tick from the prefixed demo-brief.worker.md (FX1)
        if ($null -eq $rec -or [string]$rec.summary -notmatch '^# BRIEF v5 \| demo-lane-t1 \| turn \d+ \| FIX' -or [string]$rec.title -notmatch '^demo-lane-t1 \| turn \d+ \| FIX') {
            $fails.Add("S2 record: summary='$(if ($rec) { $rec.summary })' title='$(if ($rec) { $rec.title })'")
        }
        return [pscustomobject]@{ Ok = ($fails.Count -eq 0); Detail = ($fails -join "`n") }
    }

    # ---------- T42 wrapper codemap + ambush ----------
    Invoke-Case 'T42' 'wrapper codemap + ambush (Rig v2.2): CODEMAP.md written only to <Ops>\maps\<project> from the lane''s STAGE.json work; -Out / -Root / -Work are binding errors; non -claude lane, non-plain or unknown project, a subfolder or another repository''s worktree as work, and unknown action refused; launch refuses a STAGE.json/brief project mismatch before any map is written; AMBUSH OK on a clean worktree; an ambushed brief is reported and refused at launch (nothing launched)' {
        $fails = New-Object 'System.Collections.Generic.List[string]'
        $fxW = $fxWorker.Replace('\', '/')
        $appDir = Join-Path $xWork 'src'
        [void](New-Item -ItemType Directory -Force -Path $appDir)
        $appFile = Join-Path $appDir 't42app.mjs'
        [System.IO.File]::WriteAllText($appFile, "export function t42Hello() { return 1; }`n", $enc)
        $mapOut = Join-Path $ops 'maps\demo\CODEMAP.md'
        if (Test-Path -LiteralPath $mapOut) { Remove-Item -LiteralPath $mapOut -Force }
        $evil = Join-Path $box 'evil-codemap.md'
        $testFile = Join-Path $xWork 'test\t42count.test.mjs'
        $orig = [System.IO.File]::ReadAllBytes($fxWorker)
        try {
            $m1 = Invoke-Wrapper @('-Action', 'codemap', '-Lane', 'fx-claude')
            $mapTxt = if (Test-Path -LiteralPath $mapOut) { [System.IO.File]::ReadAllText($mapOut) } else { '' }
            if ($m1.Exit -ne 0 -or $mapTxt -notmatch 't42app') { $fails.Add("codemap fx-claude: exit $($m1.Exit), map has t42app=$($mapTxt -match 't42app'): $($m1.Text)") }
            $m2 = Invoke-Wrapper @('-Action', 'codemap', '-Lane', 'fx-claude', '-Out', $evil.Replace('\', '/'))
            $m3 = Invoke-Wrapper @('-Action', 'codemap', '-Lane', 'fx-claude', '-Root', 'C:/Windows')
            if ($m2.Exit -eq 0 -or $m3.Exit -eq 0 -or (Test-Path -LiteralPath $evil)) { $fails.Add("-Out/-Root bound: $($m2.Exit) $($m3.Exit) evil=$(Test-Path -LiteralPath $evil)") }
            $m4 = Invoke-Wrapper @('-Action', 'codemap', '-Lane', 'ag-lane-t1')
            if ($m4.Exit -ne 2 -or $m4.Text -notmatch 'ending in -claude') { $fails.Add("non -claude lane: $($m4.Exit) $($m4.Text)") }
            Set-Stage 'fx-claude' @{ project = '..\evil' }
            $m5 = Invoke-Wrapper @('-Action', 'codemap', '-Lane', 'fx-claude')
            Set-Stage 'fx-claude' @{ project = 'demo' }
            if ($m5.Exit -ne 2 -or $m5.Text -notmatch 'plain project name') { $fails.Add("bad project: $($m5.Exit) $($m5.Text)") }
            # work must be, by git, the top of a linked worktree of the PROJECT's repository; project must be known
            Set-Stage 'fx-claude' @{ work = $appDir }   # a subfolder of a real worktree (*-wt\ path): not its top
            $m8 = Invoke-Wrapper @('-Action', 'codemap', '-Lane', 'fx-claude')
            Set-Stage 'fx-claude' @{ work = $xWork }
            if ($m8.Exit -ne 2 -or $m8.Text -notmatch 'not the top of its git worktree' -or $m8.Text -match '--- codemap') { $fails.Add("subfolder work: $($m8.Exit) $($m8.Text)") }
            $oRepo = Join-Path $box 't42-other'; $oWt = Join-Path $box 't42-other-wt\x'
            [void](New-Item -ItemType Directory -Force -Path $oRepo)
            foreach ($ga in @(@('init', '-q', '-b', 'main'), @('config', 'user.name', 'selftest'), @('config', 'user.email', 'selftest@example.invalid'),
                              @('config', 'commit.gpgsign', 'false'), @('config', 'core.hooksPath', (Join-Path $box 'nohooks')), @('commit', '-q', '--allow-empty', '-m', 'init'),
                              @('worktree', 'add', '-q', '-b', 'x', $oWt))) { $null = Invoke-Git (@('-C', $oRepo) + $ga) }
            Set-Stage 'fx-claude' @{ work = $oWt }      # a real linked worktree, but of ANOTHER repository
            $m9 = Invoke-Wrapper @('-Action', 'codemap', '-Lane', 'fx-claude')
            Set-Stage 'fx-claude' @{ work = $xWork; project = 'nosuchproject' }
            $m10 = Invoke-Wrapper @('-Action', 'codemap', '-Lane', 'fx-claude')
            Set-Stage 'fx-claude' @{ project = 'demo' }
            if ($m9.Exit -ne 2 -or $m9.Text -notmatch 'is not a worktree of project .demo.' -or $m9.Text -match '--- codemap') { $fails.Add("other-repo work: $($m9.Exit) $($m9.Text)") }
            if ($m10.Exit -ne 2 -or $m10.Text -notmatch 'has no readable' -or (Test-Path -LiteralPath (Join-Path $ops 'maps\nosuchproject'))) { $fails.Add("unknown project: $($m10.Exit) $($m10.Text)") }
            # launch: STAGE.json project must equal the brief's project BEFORE the map is written
            $altMap = Join-Path $ops 'maps\demo2'
            [void](New-Item -ItemType Directory -Force -Path $altMap)
            Copy-Item -LiteralPath (Join-Path $ops 'maps\demo\env.json') -Destination (Join-Path $altMap 'env.json') -Force
            Set-Stage 'fx-claude' @{ project = 'demo2' }
            $nB = Get-RegCount
            $l0 = Invoke-Wrapper @('-Action', 'launch', '-Brief', $fxW)
            Set-Stage 'fx-claude' @{ project = 'demo' }
            if ($l0.Exit -ne 2 -or $l0.Text -notmatch "STAGE\.json project 'demo2' != the brief's project 'demo'" -or $l0.Text -match '--- codemap' -or (Test-Path -LiteralPath (Join-Path $altMap 'CODEMAP.md')) -or (Get-RegCount) -ne $nB) { $fails.Add("project/brief mismatch launch: $($l0.Exit) $($l0.Text)") }
            Remove-Item -LiteralPath $altMap -Recurse -Force -ErrorAction SilentlyContinue
            $m6 = Invoke-Wrapper @('-Action', 'node', '-Lane', 'fx-claude')
            if ($m6.Exit -eq 0 -or $m6.Text -match '--- codemap') { $fails.Add("unknown action ran: $($m6.Text)") }
            $m7 = Invoke-Wrapper @('-Action', 'ambush', '-Brief', $fxW, '-Work', 'C:/Windows')
            if ($m7.Exit -eq 0 -or $m7.Text -match '--- ambush') { $fails.Add("-Work bound: $($m7.Text)") }
            $a1 = Invoke-Wrapper @('-Action', 'ambush', '-Brief', $fxW)
            if ($a1.Exit -ne 0 -or $a1.Text -notmatch 'AMBUSH OK') { $fails.Add("clean ambush: $($a1.Exit) $($a1.Text)") }
            # ambushed: the brief ingests items while a READ-ONLY test asserts an exact count
            [void](New-Item -ItemType Directory -Force -Path (Split-Path -Parent $testFile))
            [System.IO.File]::WriteAllText($testFile, "import assert from 'node:assert';`nassert.equal(items.length, 120);`n", $enc)
            $tx = [System.IO.File]::ReadAllText($fxWorker, $enc)
            $tx2 = ([regex]'(?m)^(## 1\. [^\r\n]*\r?\n)').Replace($tx, ('${1}' + "Ingest 120 new SKUs into the catalog.`r`n"), 1)
            [System.IO.File]::WriteAllText($fxWorker, $tx2, $enc)
            $a2 = Invoke-Wrapper @('-Action', 'ambush', '-Brief', $fxW)
            if ($a2.Exit -ne 0 -or $a2.Text -notmatch 'AMBUSH WARN' -or $a2.Text -notmatch 'AMB01' -or $a2.Text -notmatch 't42count\.test\.mjs') { $fails.Add("ambushed brief not reported: $($a2.Exit) $($a2.Text)") }
            $nBefore = Get-RegCount
            $l1 = Invoke-Wrapper @('-Action', 'launch', '-Brief', $fxW)
            if ($l1.Exit -ne 2 -or $l1.Text -notmatch 'AMBUSH WARN: READ-ONLY tests' -or $l1.Text -notmatch '--- codemap' -or $l1.Text -match 'LAUNCHED OK' -or (Get-RegCount) -ne $nBefore) { $fails.Add("ambushed launch not refused: $($l1.Exit) $($l1.Text)") }
        } finally {
            [System.IO.File]::WriteAllBytes($fxWorker, $orig)
            Remove-Item -LiteralPath $testFile, $appFile -Force -ErrorAction SilentlyContinue
        }
        return [pscustomobject]@{ Ok = ($fails.Count -eq 0); Detail = ($fails -join "`n") }
    }

    # ---------- T43 cadence, model, opt-in evaluator reuse + rotation ----------
    Invoke-Case 'T43' 'Rig v2.2: schedule -Plan registers nothing, every=3m by default, -ReuseEvaluator only when asked; production evaluator on claude-sonnet-5-5 (workers opus); claude-orch-run -ReuseEvaluator resumes its own evaluator (prompt = tick only) and rotates at the context cap, the turn cap, a changed evaluator config, and an unreadable state (never a throw); a dry run changes no state; a run without the flag never resumes and never touches the reuse state' {
        $fails = New-Object 'System.Collections.Generic.List[string]'
        $sched = Join-Path $repo 'scripts\claude-orch-schedule.ps1'
        $tn = 'agentops-selftest-never-registered'
        $p1 = Invoke-Native $Engine @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $sched, '-Plan', '-Ops', $ops, '-TaskName', $tn)
        $p2 = Invoke-Native $Engine @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $sched, '-Plan', '-ReuseEvaluator', '-Ops', $ops, '-TaskName', $tn)
        if ($p1.Exit -ne 0 -or $p1.Text -notmatch 'SCHEDULE PLAN \| .*\| every=3m \|' -or $p1.Text -notmatch 'reuse_evaluator=False' -or $p1.Text -match '-ReuseEvaluator') { $fails.Add("plan default: $($p1.Text)") }
        if ($p2.Exit -ne 0 -or $p2.Text -notmatch 'reuse_evaluator=True' -or $p2.Text -notmatch 'claude-orch-run\.ps1" -Ops "[^"]+" -ReuseEvaluator') { $fails.Add("plan reuse: $($p2.Text)") }
        if ($null -ne (Get-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue)) { $fails.Add('-Plan registered a task') }
        if ([string]$prodCfg.evaluator.model -ne 'claude-sonnet-5-5' -or [string]$prodCfg.worker.model -ne 'claude-opus-5-5') { $fails.Add("models: evaluator=$($prodCfg.evaluator.model) worker=$($prodCfg.worker.model)") }
        # rotation: a fresh ledger makes every open idle mirror session NEEDS_EVAL; the fake evaluator answers at once
        $rotState = Join-Path $orch 'rot-state.json'
        $rotStatus = Join-Path $orch 'rot-status.md'
        $sessF = Join-Path $orch 'claude-orch-runs\evaluator-session.json'
        $runR = { param([string[]]$X) Invoke-Native $Engine (@('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $runPs, '-Ops', $ops, '-Config', $cfgPath, '-StatePath', $rotState, '-StatusOut', $rotStatus) + @($X)) }
        $evOf = { param($R) if ($R.Text -match 'evaluator=([0-9a-f-]{36})') { $Matches[1] } else { '' } }
        $argvOf = { param($Id) $f = Join-Path $ctl "$Id.argv.txt"; if (Test-Path -LiteralPath $f) { [System.IO.File]::ReadAllText($f) } else { '' } }
        # its own finished session, so needs_eval > 0 does not depend on what earlier cases left open
        $lr = Start-Session $workerBrief '' 'worker T43'
        $sr = $lr.Sid
        if (-not $sr) { throw "T43 launch failed: $($lr.R.Text)" }
        $null = Complete-Session $sr 'HANDOFF: DONE (T43 fixture)'
        $env:FAKE_CLAUDE_AUTORELEASE = 'EVAL DONE (fake evaluator)'
        try {
            $env:FAKE_CLAUDE_CONTEXT = '1000'
            $r1 = & $runR @('-ReuseEvaluator', '-MaxTurns', '10'); $e1 = & $evOf $r1; $a1 = & $argvOf $e1
            if (-not $e1 -or $r1.Text -notmatch 'needs_eval=[1-9]' -or $r1.Text -notmatch 'reuse=new runs=1/10 context=1000/160000' -or $a1 -notmatch "--session-id`n$e1" -or $a1 -match '--resume') { $fails.Add("run1 (new): $($r1.Text)") }
            $env:FAKE_CLAUDE_CONTEXT = '170000'
            $r2 = & $runR @('-ReuseEvaluator', '-MaxTurns', '10'); $e2 = & $evOf $r2; $a2 = & $argvOf $e2
            if ($e2 -ne $e1 -or $r2.Text -notmatch 'reuse=resumed runs=2/10 context=170000/160000' -or $a2 -notmatch "--resume`n$e1") { $fails.Add("run2 (resume): $($r2.Text)") }
            $trF = @(Get-ChildItem -LiteralPath $projDir -Recurse -Filter "$e1.jsonl" -ErrorAction SilentlyContinue | Select-Object -First 1)
            $users = @()
            if ($trF.Count) { foreach ($ln in [System.IO.File]::ReadAllLines($trF[0].FullName)) { $o = $ln | ConvertFrom-Json; if ($o.type -eq 'user') { $users += [string]$o.message.content } } }
            if ($users.Count -ne 2 -or $users[0] -notmatch '^AgentOps Session Orchestrator tick' -or $users[1] -match 'AgentOps Session Orchestrator tick \(Claude Code mirror' -or $users[1] -notmatch '## Tick output' -or $users[1] -notmatch 'Next scheduled tick') { $fails.Add("resumed prompt is not tick-only: users=$($users.Count)") }
            $env:FAKE_CLAUDE_CONTEXT = '1000'
            $r3 = & $runR @('-ReuseEvaluator', '-MaxTurns', '10'); $e3 = & $evOf $r3; $a3 = & $argvOf $e3
            if (-not $e3 -or $e3 -eq $e1 -or $r3.Text -notmatch "ORCH ROTATED \| prev=$e1 \| runs=2 \| context=170000 \| reason=context" -or $r3.Text -notmatch 'reuse=new runs=1/10' -or $a3 -notmatch "--session-id`n$e3") { $fails.Add("run3 (context cap): $($r3.Text)") }
            $r4 = & $runR @('-ReuseEvaluator', '-MaxTurns', '2'); $e4 = & $evOf $r4
            if ($e4 -ne $e3 -or $r4.Text -notmatch 'reuse=resumed runs=2/2') { $fails.Add("run4 (resume): $($r4.Text)") }
            $r5 = & $runR @('-ReuseEvaluator', '-MaxTurns', '2'); $e5 = & $evOf $r5
            if (-not $e5 -or $e5 -eq $e3 -or $r5.Text -notmatch "ORCH ROTATED \| prev=$e3 \| runs=2 \| context=1000 \| reason=turns") { $fails.Add("run5 (turn cap): $($r5.Text)") }
            $hashOf = { if (Test-Path -LiteralPath $sessF) { (Get-FileHash -LiteralPath $sessF -Algorithm SHA256).Hash } else { 'missing' } }
            $hashBefore = & $hashOf
            if ($hashBefore -eq 'missing') { $fails.Add('reuse state file missing after run5') }
            $r6 = & $runR @(); $e6 = & $evOf $r6; $a6 = & $argvOf $e6
            $hashAfter = & $hashOf
            if (-not $e6 -or $e6 -eq $e5 -or $a6 -match '--resume' -or $r6.Text -match 'reuse=' -or $hashAfter -ne $hashBefore) { $fails.Add("run6 (no flag): $($r6.Text)") }
            # a dry run with a rotation due reports it and changes nothing
            $r7 = & $runR @('-ReuseEvaluator', '-MaxTurns', '1', '-DryRun')
            if ($r7.Text -notmatch "ORCH ROTATED \| prev=$e5 \| runs=1 .*reason=turns .*\| dry-run: state kept" -or (& $hashOf) -ne $hashBefore) { $fails.Add("run7 (dry-run): $($r7.Text)") }
            # the evaluator config (or prompt) changed: a resumed session would keep the old instructions -> rotate
            $cfgAlt = Join-Path $box 'cfg-alt.json'
            $ca = Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json
            $ca.evaluator.timeout_minutes = 2
            [System.IO.File]::WriteAllText($cfgAlt, ($ca | ConvertTo-Json -Depth 12), $enc)
            $r8 = Invoke-Native $Engine @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $runPs, '-Ops', $ops, '-Config', $cfgAlt, '-StatePath', $rotState, '-StatusOut', $rotStatus, '-ReuseEvaluator', '-MaxTurns', '10')
            $e8 = & $evOf $r8
            if (-not $e8 -or $e8 -eq $e5 -or $r8.Text -notmatch "ORCH ROTATED \| prev=$e5 .*reason=prompt or evaluator config changed" -or $r8.Text -notmatch 'reuse=new runs=1/10') { $fails.Add("run8 (config changed): $($r8.Text)") }
            # an unreadable state never throws (a throw would stop every later run): rotate and go on
            [System.IO.File]::WriteAllText($sessF, ('{ "session_id": "' + $e8 + '", "runs": "x", "last_context_tokens": 5 }'), $enc)
            $r9 = & $runR @('-ReuseEvaluator', '-MaxTurns', '10'); $e9 = & $evOf $r9
            if (-not $e9 -or $e9 -eq $e8 -or $r9.Text -notmatch 'reason=unreadable reuse state' -or $r9.Text -notmatch 'CLAUDE ORCH RUN OK .*reuse=new runs=1/10') { $fails.Add("run9 (bad state): $($r9.Text)") }
            $logTxt = (@(Get-ChildItem -LiteralPath (Join-Path $orch 'claude-orch-runs') -Filter '*.log' | ForEach-Object { [System.IO.File]::ReadAllText($_.FullName) }) -join "`n")
            if ($logTxt -notmatch 'ORCH ROTATED \| prev=') { $fails.Add('rotation not in the run log') }
        } finally {
            Remove-Item Env:\FAKE_CLAUDE_AUTORELEASE, Env:\FAKE_CLAUDE_CONTEXT -ErrorAction SilentlyContinue
            $null = Invoke-Tick @('-CloseSession', $sr, '-CloseTag', 'closed-test')   # frees demo-lane-t1 for T44
        }
        return [pscustomobject]@{ Ok = ($fails.Count -eq 0); Detail = ($fails -join "`n") }
    }

    # ---------- T44 WAITING: turn ended without HANDOFF.md while its background lane-run is live ----------
    Invoke-Case 'T44' 'background task (Rig v2.2): a finished turn without HANDOFF.md whose lane-run runner is live is WAITING (never NEEDS_EVAL; close / pause / hand-off refused while it waits; runner listed as left running); once the runner ends it is NEEDS_EVAL' {
        $hand = Join-Path $ops 'lanes\demo-lane-t1\HANDOFF.md'
        if (Test-Path -LiteralPath $hand) { throw 'precondition: lanes\demo-lane-t1 already has a HANDOFF.md' }
        $lw = Start-Session $workerBrief '' 'worker T44'
        $sw = $lw.Sid
        if (-not $sw) { throw "T44 launch failed: $($lw.R.Text)" }
        $bg = Start-LaneRun 'demo-lane-t1' $work 't44bg'
        $null = Complete-Session $sw 'Started the full suite in the background; waiting on it before writing HANDOFF.md.'
        $t1 = Invoke-Tick @()
        $st1 = [System.IO.File]::ReadAllText($statusOut)
        # while WAITING, close / pause / hand-off would drop the live run from tracking: all refused
        $c1 = Invoke-Tick @('-CloseSession', $sw, '-CloseTag', 'closed-test')
        $p1 = Invoke-Tick @('-MarkPaused', $sw, '-PauseReason', 'T44 pause')
        $h1 = Invoke-Tick @('-LaunchWorker', $workerBrief, '-PreviousSessionId', $sw)
        $refusedAll = ($c1.Exit -ne 0 -and $c1.Text -match 'is WAITING on its background run' -and $c1.Text -notmatch 'CLOSED OK') `
            -and ($p1.Exit -ne 0 -and $p1.Text -match 'is WAITING on its background run' -and $p1.Text -notmatch 'PAUSED OK') `
            -and ($h1.Exit -ne 0 -and $h1.Text -match 'is WAITING on its background run' -and $h1.Text -notmatch 'LAUNCHED OK')
        if ($bg.Pid -gt 0) { Stop-TrackedPid $bg.Pid }
        $t2 = Invoke-Tick @()
        $null = Invoke-Tick @('-CloseSession', $sw, '-CloseTag', 'closed-test')
        $ok = ($bg.Pid -gt 0) -and $refusedAll -and ($t1.Text -match "WAITING    $sw \| lane=demo-lane-t1 \| no HANDOFF\.md yet, background run live: lane-run t44bg $($bg.Pid)") `
            -and ($t1.Text -notmatch "NEEDS_EVAL $sw") -and ($t1.Text -match 'waiting=[1-9]') `
            -and ($st1 -match '## Waiting') -and ($st1 -match "PROCESSES: 0 stopped \(none\) \| [1-9]\d* left running \([^\r\n]*lane-run t44bg $($bg.Pid) \[$($sw.Substring(0, 8))\]") `
            -and ($t2.Text -match "NEEDS_EVAL $sw") -and ($t2.Text -notmatch "WAITING    $sw")
        return [pscustomobject]@{ Ok = $ok; Detail = "runner pid=$($bg.Pid)`n--- close/pause/handoff while WAITING:`n$($c1.Text)`n$($p1.Text)`n$($h1.Text)`n--- tick while runner live:`n$($t1.Text)`n--- status:`n$st1`n--- tick after runner ended:`n$($t2.Text)" }
    }

    # ---------- T18 bystander safety: Antigravity fixture + live orch-tick.ps1 unchanged ----------
    Write-AgState 'ag-lane-t1' 'RUNNING'
    $agHashAfter = (Get-FileHash -LiteralPath $agState -Algorithm SHA256).Hash
    $liveAfter = (Get-FileHash -LiteralPath (Join-Path $repo 'scripts\orch-tick.ps1') -Algorithm SHA256).Hash
    $statusTxt = [System.IO.File]::ReadAllText($statusOut)
    Add-Result 'T18' (($agHashAfter -eq $agHashBefore) -and ($liveAfter -eq $liveOrchTickHash) -and ($statusTxt -match '^# AgentOps Session Orchestrator \(Claude mirror\)') -and ($statusTxt -match 'PROCESSES: ')) 'Antigravity ledger fixture never written; live orch-tick.ps1 unchanged; claude-status.md written' ''

    # ---------- T45 Fail-closed kill-on-close fault injection (claude-worker-host.ps1 + claude-orch-run.ps1) ----------
    Invoke-Case 'T45' 'fail-closed kill-on-close fault injection: failed job object kills child tree, leaves 0 sleeping survivors, and aborts launch' {
        $faultDir = Join-Path $box 't45-fault'
        [void](New-Item -ItemType Directory -Force -Path $faultDir)
        $marker = 'effturbo_t45_fault_' + [guid]::NewGuid().ToString('N').Substring(0, 8)
        $hostPs = Join-Path $repo 'scripts\claude-worker-host.ps1'
        $hostExitF = Join-Path $faultDir 'exit.txt'
        $hostWorkerF = Join-Path $faultDir 'worker.json'
        $hostInF = Join-Path $faultDir 'in.txt'; [System.IO.File]::WriteAllText($hostInF, '', $enc)
        $hostOutF = Join-Path $faultDir 'out.txt'
        $hostErrF = Join-Path $faultDir 'err.txt'
        $specPath = Join-Path $faultDir 'spec.json'
        $specObj = [ordered]@{
            exe = $ps51
            args = @('-NoProfile', '-NonInteractive', '-Command', "Start-Sleep -Seconds 30; Write-Output '$marker'")
            cwd = $faultDir
            stdin = $hostInF
            stdout = $hostOutF
            stderr = $hostErrF
            exit_file = $hostExitF
            env = [ordered]@{ AGENTOPS_FAULT_JOB_FAIL = '1' }
        }
        [System.IO.File]::WriteAllText($specPath, ($specObj | ConvertTo-Json -Depth 6), $enc)
        $rh = Invoke-Native $Engine @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $hostPs, '-Spec', $specPath)
        $hostExitTxt = if (Test-Path -LiteralPath $hostExitF) { [System.IO.File]::ReadAllText($hostExitF) } else { '' }
        $survivorsA = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -and $_.CommandLine.Contains($marker) })
        foreach ($sv in $survivorsA) { Stop-TrackedPid ([int]$sv.ProcessId) }

        # Part B: claude-orch-run.ps1 -TickOnly aborts fail-closed when New-CtKillOnCloseJob throws
        $prevFault = $env:AGENTOPS_FAULT_JOB_FAIL
        $env:AGENTOPS_FAULT_JOB_FAIL = '1'
        try {
            $runSt = Join-Path $faultDir 'run-state.json'
            $runOut = Join-Path $faultDir 'run-status.md'
            $rr = Invoke-Native $Engine @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $runPs, '-Ops', $ops, '-Config', $cfgPath, '-StatePath', $runSt, '-StatusOut', $runOut, '-TickOnly')
        } finally {
            if ($null -eq $prevFault) { Remove-Item Env:\AGENTOPS_FAULT_JOB_FAIL -ErrorAction SilentlyContinue } else { $env:AGENTOPS_FAULT_JOB_FAIL = $prevFault }
        }
        $runLogs = (@(Get-ChildItem -LiteralPath (Join-Path $faultDir 'claude-orch-runs') -Filter '*.log' -ErrorAction SilentlyContinue | ForEach-Object { [System.IO.File]::ReadAllText($_.FullName) }) -join "`n")
        $okA = ($rh.Exit -eq 255) -and ($hostExitTxt -match 'exit=255') -and ($hostExitTxt -match 'fail-closed:') -and (-not (Test-Path -LiteralPath $hostWorkerF)) -and ($survivorsA.Count -eq 0)
        $okB = ($rr.Exit -eq 1) -and ($rr.Text -match 'CLAUDE ORCH RUN FAIL \| fail-closed:.*child_killed=true') -and ($runLogs -match 'FATAL fail-closed kill-on-close job failed')
        return [pscustomobject]@{
            Ok = ($okA -and $okB)
            Detail = "okA=$okA (exit=$($rh.Exit), survivors=$($survivorsA.Count), exitFile=$hostExitTxt) | okB=$okB (exit=$($rr.Exit), text=$($rr.Text), logLen=$($runLogs.Length))"
        }
    }

    # ---------- T19 Rule K: nothing this run launched is alive (identity = PID + start time) ----------
    foreach ($sid in @(Get-ChildItem -LiteralPath $reg -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })) { Track-Session $sid }
    $alive = @($tracked | Where-Object { Test-Identity $_ } | ForEach-Object { "$($_.Name) $($_.Pid)" })
    Add-Result 'T19' ($alive.Count -eq 0) "Rule K: all $($tracked.Count) tracked processes (hosts, fake workers, runner, evaluators, run.ps1) exited" ($alive -join ', ')
}
catch {
    Add-Result 'TXX' $false ('selftest aborted: ' + $_.Exception.Message) ($_.ScriptStackTrace)
}
finally {
    # Rule K safety net: kill only what this run launched, by PID + start time; taskkill stderr never throws.
    # Sweep the sandbox registry first: a launch whose output was lost (a failed case) is still known by its
    # session.json / host.json / worker.json identities.
    foreach ($sd in @(Get-ChildItem -LiteralPath $reg -Directory -ErrorAction SilentlyContinue)) {
        foreach ($pair in @(@('session.json', 'host_pid', 'host_start_ticks'), @('host.json', 'pid', 'start_ticks'), @('worker.json', 'pid', 'start_ticks'))) {
            $jf = Join-Path $sd.FullName $pair[0]
            if (-not (Test-Path -LiteralPath $jf)) { continue }
            try { $jo = Get-Content -LiteralPath $jf -Raw | ConvertFrom-Json } catch { continue }
            $jp = [int]($jo.($pair[1])); $jt = [long]($jo.($pair[2]))
            if ($jp -gt 0 -and $jt -gt 0) { Add-Tracked "$($pair[0]) $($sd.Name)" $jp $jt }
        }
    }
    $killed = New-Object 'System.Collections.Generic.List[string]'
    $prevE = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    foreach ($tp in $tracked) {
        if (Test-Identity $tp) { $null = & taskkill.exe /PID $tp.Pid /T /F 2>&1; $killed.Add("$($tp.Name) $($tp.Pid)") }
    }
    $ErrorActionPreference = $prevE
    Remove-Item Env:\FAKE_CLAUDE_PROJECTS, Env:\FAKE_CLAUDE_CTL -ErrorAction SilentlyContinue
    if (-not $Keep -and (Test-Path -LiteralPath $box)) {
        # the junction first, as a link (Directory.Delete without recursion never enters its target)
        if (Test-Path -LiteralPath $jn) { try { [System.IO.Directory]::Delete($jn) } catch { Write-Output "junction not removed: $($_.Exception.Message)" } }
        $null = Wait-For { try { Remove-Item -LiteralPath $box -Recurse -Force -ErrorAction Stop; $true } catch { $false } } 10000
    }
    $failed = @($results | Where-Object { -not $_.Ok }).Count
    $engineName = Split-Path -Leaf $Engine
    Write-Output "CLAUDE MIRROR SELFTEST engine=$engineName cases=$($results.Count) failed=$failed"
    $stillAlive = @($tracked | Where-Object { Test-Identity $_ } | ForEach-Object { "$($_.Name) $($_.Pid)" })
    $kl = if ($killed.Count) { "$($killed.Count) stopped (" + ($killed -join ', ') + ')' } else { '0 stopped (none)' }
    $ll = if ($stillAlive.Count) { "$($stillAlive.Count) left running (" + ($stillAlive -join ', ') + ')' } else { '0 left running (0)' }
    Write-Output "PROCESSES: $kl | $ll"
    if ($Keep) { Write-Output "sandbox kept: $box" }
}
exit $failed
