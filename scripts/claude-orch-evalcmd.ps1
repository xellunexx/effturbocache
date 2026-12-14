[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('tick', 'close', 'pause', 'stop', 'launch', 'gate-canon', 'gate-semantic', 'git-status', 'git-commit', 'codemap', 'ambush', 'check-goal')]
    [string]$Action,
    [string]$Session = '',
    [ValidatePattern('^[a-z][a-z0-9-]{1,39}\z')][string]$Tag = 'closed-done',
    [string]$Reason = '',
    [string]$Brief = '',
    [string]$Previous = '',
    [ValidateSet('pro', 'opus')][string]$Model = 'pro',
    [ValidateSet('preflight', 'receipt')][string]$Mode = 'preflight',
    [string]$Lane = '',
    [string]$Message = '',
    [string]$Pipeline = ''
)
# claude-orch-evalcmd.ps1 - the ONLY command the headless Claude mirror evaluator may run (its single allow rule).
# A fixed surface over the tick, the two gates and git, so worker-written text that steers the evaluator cannot
# reach a path, a config parameter or another session:
#   - Ops / Config / StatePath / StatusOut are derived from THIS script's location, never from arguments;
#   - [CmdletBinding(PositionalBinding=$false)] makes any undeclared parameter (-Config, -Ops, -StatePath,
#     -EmitWorkerPath, -ReceiptPath, abbreviations included) and any stray bare token a binding error;
#   - every child program starts through Invoke-CtNative (CommandLineToArgvW quoting: a quote inside a reason or
#     a commit message stays inside that one argument), and every value reaches the tick glued to its name
#     (-PauseReason:<text>), so a value that starts with '-' or names another parameter never binds as one;
#   - briefs must be <Ops>\briefs\<lane>-claude-brief[.worker].md (mirror namespace, never -gemini, never elsewhere);
#     launch reads the header with the tick's own reader (Get-CtBriefHeader) and refuses DEPLOY in any spelling
#     (the evaluator PAUSEs; Xel launches DEPLOY by hand);
#   - git runs only as fixed subcommands, only in the worktree a still-open mirror session of the lane was
#     launched in (git identity recorded at launch, re-checked against STAGE.json and Antigravity's claims), with
#     an explicit --git-dir/--work-tree; git-commit never runs while a worker or lane-run runner there is live;
#   - Rig v2.2: codemap (node scripts\gen-codemap.mjs) and ambush (scripts\check-test-ambush.ps1) run with paths the
#     wrapper derives itself: --root / -Work = the lane's STAGE.json work (a linked feature worktree, checked like a
#     launch), --out = <Ops>\maps\<project>\CODEMAP.md (project = STAGE.json project, a plain name); never a path
#     the evaluator passes. launch runs both first and refuses on any AMBUSH finding (pre-authorize the lines in
#     Owned + Rule I2 OBSOLETE, re-gate, relaunch - or PAUSE).
# Output: the wrapped command's output; exit code: the wrapped command's (2 = refused here).
# Windows PowerShell 5.1 & pwsh 7 compatible. ASCII only.

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_claude-transport.ps1')
$Ops = ConvertTo-CtFullPath (Split-Path -Parent $PSScriptRoot)
$tick = Join-Path $PSScriptRoot 'claude-orch-tick.ps1'
$cfg = Join-Path $Ops 'orchestrator\claude-mirror.json'
$statePath = Join-Path $Ops 'orchestrator\claude-state.json'
$statusOut = Join-Path $Ops 'orchestrator\claude-status.md'
$briefsDir = Join-Path $Ops 'briefs'
$ps51 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$script:WrapCtx = $null

function Stop-Refused([string]$Why) { Write-Output "EVALCMD REFUSED | action=$Action | $Why"; exit 2 }

function Get-WrapCtx {
    if ($null -eq $script:WrapCtx) { $script:WrapCtx = New-ClaudeCtx -ConfigPath $cfg -StatePath $statePath -Ops $Ops }
    return $script:WrapCtx
}

function Assert-Id([string]$Id, [string]$Name) {
    # \z everywhere in this file, never $: in .NET '$' also matches before a final line feed
    if ($Id -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z') { Stop-Refused "$Name must be a session UUID" }
}

function Resolve-Brief([string]$Path, [string]$Suffix) {
    # Suffix: '-brief.md' (CANON source) or '-brief.worker.md' (SEMANTIC / launch)
    if (-not $Path) { Stop-Refused '-Brief is required' }
    if ($Path -match '(^|[\\/])\.\.([\\/]|$)') { Stop-Refused '-Brief must not contain ..' }
    $full = ConvertTo-CtFullPath $Path
    $dir = Split-Path -Parent $full
    if ($dir.ToLowerInvariant() -ne $briefsDir.ToLowerInvariant()) { Stop-Refused "-Brief must be in $briefsDir" }
    $name = Split-Path -Leaf $full
    $rx = '^[a-z0-9][a-z0-9.-]*-claude' + [regex]::Escape($Suffix) + '\z'
    if ($name -cnotmatch $rx) { Stop-Refused "-Brief name must be <lane>-claude$Suffix (lowercase; mirror lanes end in -claude)" }
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { Stop-Refused "-Brief not found: $full" }
    return $full
}

function Test-SameIdent($A, $B) {
    # Strict "unchanged since launch": the SAME git dir, top folder AND common dir (a rewritten
    # <gitdir>\commondir sent a commit into another repository while the other two stayed equal - measured)
    return ((Get-CtNormPath $A.GitDir) -eq (Get-CtNormPath $B.GitDir) -and (Get-CtNormPath $A.Toplevel) -eq (Get-CtNormPath $B.Toplevel) -and
            (Get-CtNormPath $A.CommonDir) -eq (Get-CtNormPath $B.CommonDir))
}

function Resolve-LaneWork([string]$LaneId) {
    if ($LaneId -cnotmatch '^[a-z0-9][a-z0-9.-]*-claude\z') { Stop-Refused '-Lane must be a mirror lane id ending in -claude' }
    $sj = Join-Path $Ops "lanes\$LaneId\STAGE.json"
    $st = $null
    try { $st = Read-CtJson $sj } catch { $st = $null }
    if ($null -eq $st) { Stop-Refused "no readable $sj" }
    $w = [string](Get-CtProp $st 'work' '')
    $why = Test-CtFeatureWorktree $w $Ops
    if ($why) { Stop-Refused $why }
    # git runs only in the worktree a still-open mirror session of this lane was launched in (recorded by git at
    # launch), never in whatever STAGE.json names today
    $c = Get-WrapCtx
    $sess = @(Get-ClaudeSessions $c | Where-Object { $_.lane -ceq $LaneId })
    if ($sess.Count -eq 0) { Stop-Refused "no open mirror session on lane $LaneId; git runs only in a worktree a mirror worker was launched in (never after it was closed or handed off)" }
    $rec0 = $null
    foreach ($s in $sess) {
        $si = Get-CtRecIdentity $s.record
        if ($null -eq $si) { Stop-Refused "mirror session $($s.id) on lane $LaneId has no recorded git identity (launched before 2026-12-13); git is refused until it is handed off or closed" }
        if ($null -eq $rec0) { $rec0 = $si }
        elseif (-not (Test-SameIdent $si $rec0)) { Stop-Refused "open mirror sessions on lane $LaneId were launched in different worktrees; git is refused" }
    }
    $now = Resolve-CtWorkIdentity $w
    if ($now.Why) { Stop-Refused $now.Why }
    if (-not (Test-SameIdent $now $rec0)) {
        Stop-Refused "lane $LaneId STAGE.json work changed since launch: recorded $($rec0.Toplevel) (git dir $($rec0.GitDir)), now $($now.Toplevel) (git dir $($now.GitDir))"
    }
    $claims = $null
    try { $claims = Get-CtAntigravityClaims $c $Ops } catch { Stop-Refused $_.Exception.Message }
    foreach ($cl in $claims) {
        if (Test-CtClaimHit $cl '' $rec0) { Stop-Refused "worktree $($rec0.Toplevel) is held by the Antigravity orchestrator (session $($cl.Id), lane $($cl.Lane), $($cl.Status))" }
    }
    return $rec0
}

function Write-NativeResult($R) {
    foreach ($l in @($R.Out)) { Write-Output $l }
    foreach ($l in @($R.Err)) { Write-Output $l }
}

function Resolve-StageWork([string]$LaneId) {
    # The lane's feature worktree and project from its STAGE.json. The evaluator writes that file, so both values are
    # checked here, because codemap writes <Ops>\maps\<project>\CODEMAP.md, the map that Antigravity and mirror
    # workers of that project read first:
    #  - work: the top of a LINKED git worktree (git's own answer, Resolve-CtWorkIdentity, as at launch), outside Ops;
    #    a junction, subfolder, non-git folder or main checkout is refused;
    #  - project: a plain name with an existing maps\<project>\env.json, whose liveCheckout is the SAME repository
    #    (same git common dir) as work. One project's map can never be rebuilt from another repository's tree.
    if ($LaneId -cnotmatch '^[a-z0-9][a-z0-9.-]*-claude\z') { Stop-Refused '-Lane must be a mirror lane id ending in -claude' }
    $sj = Join-Path $Ops "lanes\$LaneId\STAGE.json"
    $st = $null
    try { $st = Read-CtJson $sj } catch { $st = $null }
    if ($null -eq $st) { Stop-Refused "no readable $sj" }
    $w = [string](Get-CtProp $st 'work' '')
    $why = Test-CtFeatureWorktree $w $Ops
    if ($why) { Stop-Refused $why }
    $p = [string](Get-CtProp $st 'project' '')
    if ($p -cnotmatch '^[A-Za-z0-9][A-Za-z0-9_-]{0,63}\z') { Stop-Refused "lane $LaneId STAGE.json project '$p' is not a plain project name (letters, digits, - and _)" }
    $id = Resolve-CtWorkIdentity $w
    if ($id.Why) { Stop-Refused $id.Why }
    $why = Test-CtFeatureWorktree $id.Toplevel $Ops
    if ($why) { Stop-Refused $why }
    $envF = Join-Path $Ops "maps\$p\env.json"
    $env0 = $null
    try { $env0 = Read-CtJson $envF } catch { $env0 = $null }
    if ($null -eq $env0) { Stop-Refused "project '$p' has no readable $envF (only a known project's map is written)" }
    $live = [string](Get-CtProp $env0 'liveCheckout' '')
    $lid = if ($live -and (Test-Path -LiteralPath $live -PathType Container)) { Resolve-CtWorkIdentity $live } else { $null }
    if ($null -eq $lid -or -not $lid.CommonDir) { Stop-Refused "project '$p': liveCheckout '$live' in $envF is not a git checkout, so work cannot be tied to the project" }
    if ((Get-CtNormPath $lid.CommonDir) -ne (Get-CtNormPath $id.CommonDir)) {
        Stop-Refused "work '$($id.Toplevel)' is not a worktree of project '$p' (git common dir $($id.CommonDir) != liveCheckout's $($lid.CommonDir))"
    }
    return [pscustomobject]@{ Lane = $LaneId; Work = $id.Toplevel; Project = $p }
}

function Invoke-Codemap($St) {
    # node <Ops>\scripts\gen-codemap.mjs --root <work> --out <Ops>\maps\<project>\CODEMAP.md
    $out = Join-Path $Ops "maps\$($St.Project)\CODEMAP.md"
    $node = $null
    try { $node = Get-CtNodeExe } catch { Stop-Refused $_.Exception.Message }
    $r = Invoke-CtNative $node @((Join-Path $PSScriptRoot 'gen-codemap.mjs'), '--root', $St.Work, '--out', $out) $Ops
    # printed here, straight to stdout: Write-Output inside a function whose result is assigned would be captured
    # into that result and never shown (measured)
    Write-ToolText "--- codemap lane=$($St.Lane) root=$($St.Work) out=$out (exit $($r.Exit))" $r
    return $r
}

function Write-ToolText([string]$Head, $R) {
    [Console]::Out.WriteLine($Head)
    foreach ($l in @(@($R.Out) + @($R.Err))) { if ($null -ne $l) { [Console]::Out.WriteLine([string]$l) } }
    [Console]::Out.Flush()
}

function Invoke-Ambush($St, [string]$BriefPath) {
    # check-test-ambush.ps1 -Work:<work> -Brief:<worker brief>: 0-token scan of READ-ONLY tests that collide with the brief
    $r = Invoke-CtNative $ps51 @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $PSScriptRoot 'check-test-ambush.ps1'),
                                 "-Work:$($St.Work)", "-Brief:$BriefPath")
    Write-ToolText "--- ambush lane=$($St.Lane) work=$($St.Work) (exit $($r.Exit))" $r
    $warn = @(@($r.Out) | Where-Object { $_ -match '^AMBUSH WARN\b' }).Count -gt 0
    return [pscustomobject]@{ R = $r; Warn = $warn }
}

function Read-WorkerBriefHeader([string]$BriefPath) {
    # The tick's own header reader on the bytes of a resolved worker brief; header lane must equal the file's lane
    $text = [System.Text.Encoding]::UTF8.GetString([System.IO.File]::ReadAllBytes($BriefPath))
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
    $h = Get-CtBriefHeader $text
    if ($h.Why) { Stop-Refused $h.Why }
    $fileLane = (Split-Path -Leaf $BriefPath) -replace '-brief\.worker\.md$', ''
    if ($h.Lane -cne $fileLane) { Stop-Refused "brief header lane '$($h.Lane)' != file name lane '$fileLane'" }
    return [pscustomobject]@{ H = $h; Text = $text }
}

function Invoke-Tick([string[]]$ModeArgs) {
    # every value glued to its name (-Name:value) = one argument that always binds to that name (measured: a
    # separate value starting with '-' fails to bind, a glued one binds as text)
    $all = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $tick,
             "-Ops:$Ops", "-Config:$cfg", "-StatePath:$statePath", "-StatusOut:$statusOut") + @($ModeArgs)
    $r = Invoke-CtNative $ps51 $all
    Write-NativeResult $r
    exit $r.Exit
}

function Invoke-Gate([string]$Script, [string[]]$GateArgs) {
    $r = Invoke-CtNative $ps51 (@('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $briefsDir $Script)) + @($GateArgs))
    Write-NativeResult $r
    exit $r.Exit
}

function Invoke-Git($Ident, [string[]]$GitArgs) {
    # explicit --git-dir/--work-tree of the recorded worktree; fsmonitor off (Get-CtGitBaseArgs)
    return (Invoke-CtNative (Get-CtGitExe) (@(Get-CtGitBaseArgs $Ident) + @($GitArgs)) $Ident.Toplevel)
}

switch ($Action) {
    'tick' { Invoke-Tick @() }
    'close' { Assert-Id $Session '-Session'; Invoke-Tick @("-CloseSession:$Session", "-CloseTag:$Tag") }
    'stop' { Assert-Id $Session '-Session'; Invoke-Tick @("-StopSession:$Session") }
    'pause' {
        Assert-Id $Session '-Session'
        $r = ($Reason -replace '[\x00-\x1F\x7F]', ' ').Trim()
        if (-not $r) { Stop-Refused '-Reason is required' }
        if ($r.Length -gt 400) { $r = $r.Substring(0, 400) }
        Invoke-Tick @("-MarkPaused:$Session", "-PauseReason:$r")
    }
    'launch' {
        $b = Resolve-Brief $Brief '-brief.worker.md'
        if ($Previous) { Assert-Id $Previous '-Previous' }
        # Early refusals with the tick's own header reader; the tick re-checks the bytes it launches
        $hb = Read-WorkerBriefHeader $b
        $h = $hb.H
        if (Test-CtBriefDeploy $hb.Text $h.Kind) { Stop-Refused 'DEPLOY briefs are never auto-launched by the evaluator; PAUSE the session for Xel' }
        # Rig v2.2, required before every evaluator launch: fresh CODEMAP.md for the worker, and no READ-ONLY test
        # that the brief would ambush (a worker that hits one ends its turn with 0 edits under Rule I3)
        $st = Resolve-StageWork $h.Lane
        # CANON's rule (STAGE.json project == the brief's maps\<project>\ENV.md), checked BEFORE the map is written:
        # the tick re-runs CANON, but only after this refresh
        $bpm = [regex]::Match($hb.Text, '(?m)^- \*\*Staged by:\*\*[^\r\n]*?maps\\([A-Za-z0-9._-]+)\\ENV\.md')
        if (-not $bpm.Success -or $bpm.Groups[1].Value -cne $st.Project) {
            Stop-Refused "STAGE.json project '$($st.Project)' != the brief's project '$(if ($bpm.Success) { $bpm.Groups[1].Value })' (Staged by line, maps\<project>\ENV.md)"
        }
        $cm = Invoke-Codemap $st
        if ($cm.Exit -ne 0) { Stop-Refused "codemap refresh failed (exit $($cm.Exit)); launch needs a fresh maps\$($st.Project)\CODEMAP.md - PAUSE the session with this reason" }
        $am = Invoke-Ambush $st $b
        if ($am.R.Exit -ne 0) { Stop-Refused "check-test-ambush failed (exit $($am.R.Exit)); PAUSE the session with this reason" }
        if ($am.Warn) { Stop-Refused 'AMBUSH WARN: READ-ONLY tests listed above collide with this brief. Pre-authorize exactly those files/lines in the source brief Owned (Write line) with Rule I2 OBSOLETE, re-run gate-canon / gate-semantic / ambush, then launch - or PAUSE for Xel' }
        $a = @("-LaunchWorker:$b", "-Model:$Model")
        if ($Previous) { $a += @("-PreviousSessionId:$Previous") }
        Invoke-Tick $a
    }
    'gate-canon' {
        $b = Resolve-Brief $Brief '-brief.md'
        Invoke-Gate 'check-brief-v5.ps1' @($b, "-Ops:$Ops")
    }
    'gate-semantic' {
        $b = Resolve-Brief $Brief '-brief.worker.md'
        $m = if ($Mode -eq 'receipt') { '-RequireReceipt' } else { '-PreflightOnly' }
        Invoke-Gate 'check-brief-semantic.ps1' @($b, "-Ops:$Ops", $m)
    }
    'codemap' {
        # refresh <Ops>\maps\<project>\CODEMAP.md from the lane's feature worktree (before staging the next lane)
        $st = Resolve-StageWork $Lane
        $cm = Invoke-Codemap $st
        exit $cm.Exit
    }
    'ambush' {
        $b = Resolve-Brief $Brief '-brief.worker.md'
        $hb = Read-WorkerBriefHeader $b
        $st = Resolve-StageWork $hb.H.Lane
        $am = Invoke-Ambush $st $b
        exit $am.R.Exit
    }
    'check-goal' {
        if ($Pipeline -cnotmatch '^[a-z0-9][a-z0-9._-]{0,63}\z') { Stop-Refused '-Pipeline must be a plain lowercase pipeline slug' }
        $goalF = Join-Path $Ops "orchestrator\goals\$Pipeline.json"
        if (-not (Test-Path -LiteralPath $goalF -PathType Leaf)) { Stop-Refused "goal file not found: $goalF" }
        $node = $null
        try { $node = Get-CtNodeExe } catch { Stop-Refused $_.Exception.Message }
        $cli = Join-Path $Ops 'bin\effturbocache.mjs'
        if (-not (Test-Path -LiteralPath $cli -PathType Leaf)) { Stop-Refused "CLI missing: $cli" }
        $r = Invoke-CtNative $node @($cli, 'check-goal', $goalF, '--verify', '--strict', '--force') $Ops
        Write-NativeResult $r
        exit $r.Exit
    }
    'git-status' {
        $id = Resolve-LaneWork $Lane
        # --ignore-submodules=all: status never starts a child git inside a (planted) submodule's repository
        foreach ($g in @(@('status', '--short', '--branch', '--ignore-submodules=all'), @('diff', '--cached', '--name-only'), @('log', '--oneline', '-3'))) {
            $r = Invoke-Git $id $g
            Write-Output "--- git $($g -join ' ') (exit $($r.Exit))"
            Write-NativeResult $r
        }
        exit 0
    }
    'git-commit' {
        $id = Resolve-LaneWork $Lane
        # Never while a worker or a lane-run runner of this worktree is live: its half-done edits would land in the
        # commit. (git-status stays allowed: it changes nothing.)
        # Every session ever launched in this worktree counts here, closed ones included, and every live runner of
        # their lanes at any time (not the kill-ownership window): "is anything still running there" is not "what
        # may I kill" (a handed-off predecessor's runner and a runner of Xel's resume were missed before)
        $c = Get-WrapCtx
        foreach ($s in @(Get-ClaudeSessions $c -IncludeArchived)) {
            $si = Get-CtRecIdentity $s.record
            if ($null -eq $si -or -not (Test-CtSameWorktree $si $id)) { continue }
            if ($s.state.runState -eq 'RUN_STATE_RUNNING') { Stop-Refused "mirror session $($s.id) in this worktree is live ($($s.how)); commit only after its turn has ended" }
            foreach ($rr in (Get-CtLaneRunners $c $s.record -AnyTime)) { Stop-Refused "lane-run runner $($rr.Tag) (pid $($rr.Pid), $($rr.Class)) on lane $($s.lane) is live in this worktree; commit only after it has ended" }
        }
        $msg = ($Message -replace '[\x00-\x1F\x7F]', ' ').Trim()
        if (-not $msg) { Stop-Refused '-Message is required' }
        if ($msg.Length -gt 200) { Stop-Refused '-Message over 200 characters' }
        $staged = Invoke-Git $id @('diff', '--cached', '--name-only')
        if ($staged.Exit -ne 0) { Write-NativeResult $staged; exit $staged.Exit }
        $files = @($staged.Out | Where-Object { $_ -and $_.Trim() })
        if ($files.Count -eq 0) { Stop-Refused 'nothing staged in the worktree' }
        if (@($files | Where-Object { $_ -match '(^|/)\.devin/' }).Count -gt 0) { Stop-Refused 'staged files include .devin/' }
        $r = Invoke-Git $id @('commit', '-m', $msg)   # hooks run normally (never --no-verify)
        Write-NativeResult $r
        exit $r.Exit
    }
}
