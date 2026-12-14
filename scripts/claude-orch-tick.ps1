[CmdletBinding(PositionalBinding = $false)]   # a stray bare token is a binding error, never a -CloseSession id
param(
    [string]$StatePath  = 'C:\Users\ochak\agentops\orchestrator\claude-state.json',
    [string]$StatusOut  = 'C:\Users\ochak\agentops\orchestrator\claude-status.md',
    [string]$Ops        = 'C:\Users\ochak\agentops',
    [string]$Config     = '',
    [string]$CloseSession = '',
    [string]$CloseTag     = 'closed-done',
    [string]$LaunchWorker = '',
    [string]$ProjectId    = '',
    [string]$Title        = '',
    [string]$Model        = 'pro',
    [string]$PreviousSessionId = '',
    [string]$MarkPaused   = '',
    [string]$PauseReason  = '',
    [string]$StopSession  = ''
)

# AgentOps Session Orchestrator - Claude Code mirror of scripts\orch-tick.ps1
# (track -> evaluate -> close OR next-turn-prompt per v5, nothing else).
# Same params, stdout lines, ledger schema (agentops-orch-state/2) and gate calls as orch-tick.ps1; only the
# transport differs (_claude-transport.ps1). Own ledger: orchestrator\claude-state.json. It never writes the
# Antigravity ledger (state.json) and refuses lanes/worktrees that Antigravity holds.
# Added on top of a straight mirror: -StopSession (Rule K), explicit -Ops to both gates, live-checkout refusal,
# Antigravity-claim refusal, enforced max_concurrent, refusal to archive a RUNNING worker.
# Windows PowerShell 5.1 & pwsh 7 compatible. ASCII only.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
. (Join-Path $PSScriptRoot '_claude-transport.ps1')

if (-not $Config) { $Config = Join-Path $Ops 'orchestrator\claude-mirror.json' }
$gateDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'briefs'
$nowLocal = Get-Date -Format 'yyyy-MM-dd HH:mm'

$orchDir = Split-Path -Parent $StatePath
if (-not (Test-Path -LiteralPath $orchDir)) { [void](New-Item -ItemType Directory -Force -Path $orchDir) }

$ctx = New-ClaudeCtx -ConfigPath $Config -StatePath $StatePath -Ops $Ops
$selfId = Get-ClaudeSelfSessionId

# One ledger, one writer: every tick mode (scheduled, evaluator, manual -LaunchWorker) does load -> modify -> save
# under this lock, so concurrent ticks never lose each other's updates. Keyed by the ledger path, so sandboxes and
# the live ledger never block each other. Released by process exit (an abandoned mutex is acquired normally).
$ledgerKey = [System.BitConverter]::ToString(([System.Security.Cryptography.SHA256]::Create()).ComputeHash(
    [System.Text.Encoding]::UTF8.GetBytes((ConvertTo-CtFullPath $StatePath).ToLowerInvariant()))).Replace('-', '').Substring(0, 16)
$script:LedgerMutex = New-Object System.Threading.Mutex($false, "Local\AgentOpsClaudeLedger-$ledgerKey")
$script:GotLedgerMutex = $false
try { $script:GotLedgerMutex = $script:LedgerMutex.WaitOne(60000) } catch [System.Threading.AbandonedMutexException] { $script:GotLedgerMutex = $true }
if (-not $script:GotLedgerMutex) { throw "Ledger busy for 60 s (another claude-orch-tick holds $StatePath); nothing changed" }
try {

function Get-SafeProp($Obj, [string]$Path) {
    $cur = $Obj
    foreach ($part in $Path.Split('.')) {
        if ($null -eq $cur -or $cur -is [string]) { return $null }
        $p = $cur.PSObject.Properties[$part]
        if ($null -eq $p) { return $null }
        $cur = $p.Value
    }
    return $cur
}

function Load-State {
    if (Test-Path -LiteralPath $StatePath) {
        $st = Read-CtJson $StatePath
        if ($null -eq $st) { throw "Ledger $StatePath exists but is empty/unreadable; refusing to start a fresh one over it" }
        return $st
    }
    return [pscustomobject]@{
        schema         = 'agentops-orch-state/2'
        updated_at     = "$nowLocal Europe/Sofia"
        max_concurrent = [int](Get-CtProp $ctx.Config 'max_concurrent' 2)
        ignore_ids     = @()
        sessions       = [pscustomobject]@{}
    }
}

function Save-State($st) {
    $st.updated_at = "$nowLocal Europe/Sofia"
    Write-CtText $StatePath (($st | ConvertTo-Json -Depth 10) + "`r`n")   # atomic replace, never a missing-file gap
}

function Get-SessionRec($st, [string]$Id) {
    if ($null -eq $st.sessions) { return $null }
    $prop = $st.sessions.PSObject.Properties[$Id]
    if ($null -eq $prop) { return $null }
    return $prop.Value
}

function Set-SessionRec($st, [string]$Id, $Val) {
    if ($null -eq $st.sessions) { $st | Add-Member -NotePropertyName 'sessions' -NotePropertyValue ([pscustomobject]@{}) -Force }
    if ($null -ne $st.sessions.PSObject.Properties[$Id]) {
        $st.sessions.$Id = $Val
    } else {
        $st.sessions | Add-Member -NotePropertyName $Id -NotePropertyValue $Val
    }
}

function Test-HoldsWorktree($Conv, [string]$WorkN, $Ident) {
    # Does another mirror session hold this worktree? By git identity when its record has one, else by path.
    $oi = Get-CtRecIdentity $Conv.record
    if ($null -ne $oi) { return (Test-CtSameWorktree $oi $Ident) }
    return [bool]($Conv.work -and (Get-CtNormPath $Conv.work) -eq $WorkN)
}

function Get-WaitingRunners($Conv) {
    # Rig v2.2 WAITING, one rule for the idle loop and for every action that would close, pause or hand off a
    # session: an idle session with no <LANE>\HANDOFF.md whose OWN verified lane-run runner (class 'ours': this
    # session's window, lane-run.ps1 for this lane by its command line) is live, for at most waiting_max_minutes
    # after its turn ended. Unverified runners never make a session WAITING (-StopSession cannot reach them).
    $none = @()
    if ($null -eq $Conv -or $Conv.state.runState -eq 'RUN_STATE_RUNNING') { return $none }
    $ln = [string]$Conv.lane
    if (-not $ln -or $ln -notmatch '^[A-Za-z0-9._-]+\z') { return $none }
    if (Test-Path -LiteralPath (Join-Path $Ops "lanes\$ln\HANDOFF.md")) { return $none }
    $cap = [double](Get-CtProp $ctx.Config 'waiting_max_minutes' 120)
    $ef = [string](Get-CtProp $Conv.record 'exit_file' '')
    if ($ef -and (Test-Path -LiteralPath $ef -PathType Leaf)) {
        if (((Get-Date).ToUniversalTime() - (Get-Item -LiteralPath $ef).LastWriteTimeUtc).TotalMinutes -gt $cap) { return $none }
    }
    return @(Get-CtLaneRunners $ctx $Conv.record | Where-Object { $_.Class -eq 'ours' })
}

function Assert-NotWaiting($Conv, [string]$What) {
    $w = @(Get-WaitingRunners $Conv)
    if ($w.Count -gt 0) {
        throw "Session $($Conv.id) is WAITING on its background run ($((@($w | ForEach-Object { "lane-run $($_.Tag) $($_.Pid)" })) -join ', ')) with no HANDOFF.md yet; $What would drop that run from tracking. Let it finish, or stop it first: claude-orch-tick.ps1 -StopSession $($Conv.id)"
    }
}

$state = Load-State

# --- ACTION MODE 1: Close & archive a finished session ---
if ($CloseSession) {
    # \z, never $: '$' also matches before a final line feed ('closed-done\n' passed)
    if ($CloseTag -cnotmatch '^[a-z][a-z0-9-]{1,39}\z') { throw "-CloseTag '$CloseTag' must match ^[a-z][a-z0-9-]{1,39} and nothing more (e.g. closed-done)" }
    $conv = Get-ClaudeSession $ctx $CloseSession   # throws on an unknown id (parity: the API call is mandatory)
    if ($conv.state.runState -eq 'RUN_STATE_RUNNING') {
        throw "Session $CloseSession is RUNNING; archiving it would orphan a live worker (Rule K). Stop it first: claude-orch-tick.ps1 -StopSession $CloseSession"
    }
    Assert-NotWaiting $conv 'closing it'
    if ($CloseTag -eq 'closed-shipped') {
        $closeLane = [string]$conv.lane
        $closePipe = ($closeLane -replace '-t[0-9]+[a-z]?(-(claude|gemini))?\z', '')
        $goalPath = Join-Path $Ops "orchestrator\goals\$closePipe.json"
        if (Test-Path -LiteralPath $goalPath -PathType Leaf) {
            $cli = Join-Path (Split-Path -Parent $PSScriptRoot) 'bin\effturbocache.mjs'
            if (Test-Path -LiteralPath $cli -PathType Leaf) {
                $node = Get-CtNodeExe
                $gr = Invoke-CtNative $node @($cli, 'check-goal', $goalPath, '--verify', '--strict', '--force') $Ops
                if ($gr.Exit -ne 0) {
                    throw "SHIP_LOCKED on $goalPath (exit=$($gr.Exit)): $($gr.Out -join ' | ')"
                }
            }
        }
    }
    Set-ClaudeArchived $ctx $CloseSession @($CloseTag)
    $rec = Get-SessionRec $state $CloseSession
    Set-SessionRec $state $CloseSession ([ordered]@{
        lane          = if ($rec -and (Get-SafeProp $rec 'lane')) { [string]$rec.lane } else { $conv.lane }
        project_id    = if ($rec -and (Get-SafeProp $rec 'project_id')) { [string]$rec.project_id } else { [string]$conv.metadata.projectId }
        status        = 'CLOSED'
        close_tag     = $CloseTag
        last_update   = [string]$conv.state.updateTime
        evaluated_at  = "$nowLocal Europe/Sofia"
        note          = "Archived ($CloseTag)"
    })
    Save-State $state
    Write-Output "CLOSED OK | session=$CloseSession | tag=$CloseTag"
    exit 0
}

# --- ACTION MODE 2: Pause a session awaiting human decision (do not archive, do not reprompt) ---
if ($MarkPaused) {
    $rec = Get-SessionRec $state $MarkPaused
    $c = $null
    $upd = ''
    $lane = ''
    try {
        $c = Get-ClaudeSession $ctx $MarkPaused
        $upd = [string]$c.state.updateTime
        $lane = $c.lane
    } catch {}
    if ($c) { Assert-NotWaiting $c 'pausing it' }
    Set-SessionRec $state $MarkPaused ([ordered]@{
        lane          = if ($rec -and (Get-SafeProp $rec 'lane')) { [string]$rec.lane } else { $lane }
        project_id    = if ($rec -and (Get-SafeProp $rec 'project_id')) { [string]$rec.project_id } else { '' }
        status        = 'PAUSED_HUMAN'
        last_update   = $upd
        evaluated_at  = "$nowLocal Europe/Sofia"
        note          = if ($PauseReason) { $PauseReason } else { 'Waiting for Xel decision' }
    })
    Save-State $state
    Write-Output "PAUSED OK | session=$MarkPaused | reason=$PauseReason"
    exit 0
}

# --- ACTION MODE 2b (mirror only): Rule K stop of a worker this mirror launched ---
if ($StopSession) {
    $r = Stop-ClaudeSession $ctx $StopSession
    $stoppedTxt = if (@($r.Stopped).Count) { @($r.Stopped) -join ', ' } else { 'none' }
    $leftTxt = if (@($r.Left).Count) { @($r.Left) -join ', ' } else { '0' }
    $procLine = "PROCESSES: $(@($r.Stopped).Count) stopped ($stoppedTxt) | $(@($r.Left).Count) left running ($leftTxt)"
    if ($r.Result -eq 'stopped') {
        $rec = Get-SessionRec $state $StopSession
        if ($rec) {
            $rec | Add-Member -NotePropertyName 'note' -NotePropertyValue "Stopped (taskkill /T: $stoppedTxt) at $nowLocal" -Force
            Set-SessionRec $state $StopSession $rec
            Save-State $state
        }
        Write-Output "STOPPED OK | session=$StopSession | pid=$($r.Pid)"
        Write-Output $procLine
        exit 0
    }
    if ($r.Result -eq 'interactive') {
        Write-Output "STOP REFUSED | session=$StopSession | reason=held by an interactive claude -r session or a recent resume (Xel's, not launched by this mirror); close it yourself"
        Write-Output $procLine   # measured: this session's live runners are listed as left running
        exit 2
    }
    if ($r.Result -eq 'archived') {
        Write-Output "STOP REFUSED | session=$StopSession | reason=archived (closed or handed off); nothing is killed through it - a lane-run runner it left is listed below as left running (stop it by hand: taskkill /PID <pid> /T /F)"
        Write-Output $procLine
        exit 2
    }
    if ($r.Result -eq 'stop-failed') {
        Write-Output "STOP FAILED | session=$StopSession | still alive: $leftTxt"
        Write-Output $procLine
        exit 1
    }
    Write-Output "STOP NOOP | session=$StopSession | reason=not running"
    Write-Output 'PROCESSES: 0 stopped (none) | 0 left running (0)'
    exit 0
}

# --- ACTION MODE 3: Launch v5+semantic-gated next turn and archive previous session ---
if ($LaunchWorker) {
    if (-not (Test-Path -LiteralPath $LaunchWorker -PathType Leaf)) {
        throw "Worker brief not found: $LaunchWorker"
    }
    # The brief is read ONCE. Every check below and the launch itself use these bytes, written to a same-name copy
    # in a private folder: an edit of the brief after the checks never reaches the worker (TOCTOU), and every
    # check reads the header the same way as the wrapper (Get-CtBriefHeader, one reader).
    $briefBytes = [System.IO.File]::ReadAllBytes((ConvertTo-CtFullPath $LaunchWorker))
    $promptText = [System.Text.Encoding]::UTF8.GetString($briefBytes)
    if ($promptText.Length -gt 0 -and $promptText[0] -eq [char]0xFEFF) { $promptText = $promptText.Substring(1) }
    $hdr = Get-CtBriefHeader $promptText
    # Namespace first (before any gate runs): the mirror never launches on an Antigravity (-gemini) lane
    if ($hdr.Lane -match '(?i)-gemini$') { throw "LAUNCH REFUSED: lane $($hdr.Lane) is in the Antigravity (-gemini) namespace; the mirror never runs on it" }
    if ($hdr.Why) { throw "LAUNCH REFUSED: $($hdr.Why) (in $LaunchWorker)" }
    $laneName = $hdr.Lane
    if (-not $Title) { $Title = "$laneName | turn $($hdr.Turn) | $($hdr.Kind)" }
    # An evaluator (AGENTOPS_ORCH_SELF_ID, set by claude-orch-run.ps1) never launches DEPLOY in any spelling.
    # Xel's own manual -LaunchWorker of a DEPLOY brief still works.
    if ($selfId -and (Test-CtBriefDeploy $promptText $hdr.Kind)) {
        throw 'LAUNCH REFUSED: DEPLOY briefs are never auto-launched by the evaluator; PAUSE the session for Xel (Xel launches DEPLOY by hand)'
    }

    $launchDir = Join-Path (Join-Path $orchDir 'claude-launch') ([guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Force -Path $launchDir)
    $checked = Join-Path $launchDir ([System.IO.Path]::GetFileName($LaunchWorker))   # same name: SEMANTIC binds by name + sha
    [System.IO.File]::WriteAllBytes($checked, $briefBytes)
    $keepCopy = $false
    try {
        # Mandatory v5 CANON (-NoEmit) + SEMANTIC gate check before launching (same calls as orch-tick.ps1, plus -Ops),
        # on the checked copy
        $cOut = & (Join-Path $gateDir 'check-brief-v5.ps1') $checked -NoEmit -Ops $Ops 2>&1
        if ($LASTEXITCODE -ne 0) { throw "CANON v5 FAIL on ${LaunchWorker}: $($cOut -join '; ')" }
        $sOut = & (Join-Path $gateDir 'check-brief-semantic.ps1') $checked -Ops $Ops 2>&1
        if ($LASTEXITCODE -ne 0) { throw "SEMANTIC FAIL on ${LaunchWorker}: $($sOut -join '; ')" }

        # The previous session is checked BEFORE anything launches: unknown or still running = refuse, so a refusal
        # never leaves a new worker behind and a live worker is never archived out of tracking (Rule K).
        $pc = $null
        if ($PreviousSessionId) {
            $pc = Get-ClaudeSession $ctx $PreviousSessionId   # throws on an unknown / malformed id
            # Only an OPEN session hands off. A closed one would re-open its worktree's staged files to D7's
            # hand-off exemption (measured bypass) and rewrite its own CLOSED ledger entry.
            if ([bool](Get-CtProp $pc.record 'archived' $false)) {
                throw "LAUNCH REFUSED: previous session $PreviousSessionId is already closed or handed off; only an open session can hand off"
            }
            if ($pc.state.runState -eq 'RUN_STATE_RUNNING') {
                throw "LAUNCH REFUSED: previous session $PreviousSessionId is RUNNING ($($pc.how)); hand off only a finished turn"
            }
            Assert-NotWaiting $pc 'handing it off'
        }

        # Worker cwd = the lane's staged worktree (claude has no --cwd flag; the process starts in it)
        $stagePath = Join-Path $Ops "lanes\$laneName\STAGE.json"
        $stage = Read-CtJson $stagePath
        if ($null -eq $stage) { throw "LAUNCH REFUSED: $stagePath missing (stage the lane first)" }
        $workRaw = [string](Get-CtProp $stage 'work' '')
        if ([bool](Get-CtProp $ctx.Config 'require_worktree' $true)) {
            $why = Test-CtFeatureWorktree $workRaw $Ops
            if ($why) { throw "LAUNCH REFUSED: $why" }
        } elseif (-not $workRaw -or $workRaw -match '(^|[\\/])\.\.([\\/]|$)' -or -not (Test-Path -LiteralPath $workRaw -PathType Container)) {
            throw "LAUNCH REFUSED: STAGE.json work dir missing, not a folder, or has a '..' segment: '$workRaw'"
        }
        $work = ConvertTo-CtFullPath $workRaw   # one normalized path for every check below AND for the worker's cwd
        $workN = $work.ToLowerInvariant()
        # Which repository it really is, from git: the TOP of a linked worktree (a subfolder, junction or \\?\
        # spelling of one is refused), recorded in session.json so the wrapper runs git only there
        $ident = Resolve-CtWorkIdentity $work
        if ($ident.Why) { throw "LAUNCH REFUSED: $($ident.Why)" }
        $topN = Get-CtNormPath $ident.Toplevel
        $opsN = Get-CtNormPath $Ops
        if ($topN -eq $opsN -or $topN.StartsWith($opsN + '\')) { throw "LAUNCH REFUSED: worktree $($ident.Toplevel) is inside the ops folder" }
        # The worker follows the brief's <WORK>; the checks above test STAGE.json work. Bind them: they must be equal.
        if ($promptText -match '`<WORK>=([^`]+)`') {
            $briefWork = $Matches[1].Trim()
            $bwN = ''
            try { $bwN = (ConvertTo-CtFullPath $briefWork).ToLowerInvariant() } catch { $bwN = '' }
            if ($bwN -ne $workN) { throw "LAUNCH REFUSED: brief <WORK>=$briefWork != STAGE.json work $work" }
        } else {
            throw 'LAUNCH REFUSED: brief has no <WORK>=... path in its Paths line'
        }
        if (-not $ProjectId) { $ProjectId = [string](Get-CtProp $stage 'project' '') }

        # A new worker would commit files someone else staged as its own: a worktree with a non-empty index takes
        # only a hand-off from the session that was launched in that same worktree (Xel D7, 2026-12-13)
        $staged = @()
        try { $staged = @(Get-CtStagedFiles $ident) } catch { throw "LAUNCH REFUSED: $($_.Exception.Message)" }
        if ($staged.Count -gt 0) {
            # own worktree = same git identity; a session recorded before identities existed is matched by its path
            # (Test-HoldsWorktree), so its own hand-off is not stalled
            $own = ($null -ne $pc) -and (Test-HoldsWorktree $pc $workN $ident)
            if (-not $own) {
                $shown = (@($staged | Select-Object -First 5)) -join ', '
                throw "LAUNCH REFUSED: worktree $($ident.Toplevel) already has $($staged.Count) staged file(s) ($shown); a new worker would commit them as its own. Commit or unstage them first (only a hand-off from the session launched in this worktree keeps them)"
            }
        }

        $claims = $null
        try { $claims = Get-CtAntigravityClaims $ctx $Ops } catch { throw "LAUNCH REFUSED: $($_.Exception.Message)" }
        foreach ($cl in $claims) {
            if (Test-CtClaimHit $cl $laneName $ident) {
                throw "LAUNCH REFUSED: lane/worktree held by the Antigravity orchestrator (session $($cl.Id), lane $($cl.Lane), $($cl.Status), work $($cl.Work))"
            }
        }

        $maxC = [int](Get-CtProp $ctx.Config 'max_concurrent' 2)
        $all = @(Get-ClaudeSessions $ctx)
        $live = @($all | Where-Object { $_.state.runState -eq 'RUN_STATE_RUNNING' })
        if ($live.Count -ge $maxC) {
            throw "LAUNCH REFUSED: max_concurrent=$maxC Claude workers already RUNNING ($(($live | ForEach-Object { $_.id }) -join ', '))"
        }
        foreach ($l in $live) {
            if ($l.lane -eq $laneName -or (Test-HoldsWorktree $l $workN $ident)) {
                throw "LAUNCH REFUSED: a Claude worker is already RUNNING on lane $($l.lane) / $($l.work) (session $($l.id))"
            }
        }
        # Idle but not closed mirror sessions (NEEDS_EVAL / PAUSED_HUMAN) still hold their lane and worktree, exactly
        # like Antigravity's PAUSED_HUMAN claims; only the session being handed off (-PreviousSessionId) releases them.
        foreach ($o in $all) {
            if ($o.state.runState -eq 'RUN_STATE_RUNNING' -or $o.id -eq $PreviousSessionId) { continue }
            if ($o.lane -eq $laneName -or (Test-HoldsWorktree $o $workN $ident)) {
                # idle + not closed = PAUSED_HUMAN or awaiting evaluation (a stale ledger 'RUNNING' is not the state)
                $os = if ([string](Get-SafeProp (Get-SessionRec $state $o.id) 'status') -eq 'PAUSED_HUMAN') { 'PAUSED_HUMAN' } elseif (@(Get-WaitingRunners $o).Count -gt 0) { 'WAITING on its background run' } else { 'NEEDS_EVAL' }
                throw "LAUNCH REFUSED: lane $($o.lane) / $($o.work) is held by mirror session $($o.id) ($os); hand it off with -PreviousSessionId $($o.id) or close it first"
            }
        }

        $resolvedModel = Resolve-ClaudeModel $ctx $Model
        try {
            $newId = New-ClaudeSession -Ctx $ctx -Title $Title -Model $resolvedModel -Tags @('orchestrated', 'v5') `
                -PromptFile $checked -ProjectId $ProjectId -Lane $laneName -Work $work -Identity $ident -StagedAtLaunch $staged
        } catch {
            $keepCopy = $true   # a failed launch keeps the exact checked bytes for inspection
            throw "New-ClaudeSession failed (checked copy kept: $checked): $($_.Exception.Message)"
        }
        if (-not $newId) { $keepCopy = $true; throw "New-ClaudeSession returned no session ID (checked copy kept: $checked)" }
    } finally {
        # New-ClaudeSession copied the checked bytes to <session>\prompt.md; a refusal launched nothing
        if (-not $keepCopy) { Remove-Item -LiteralPath $launchDir -Recurse -Force -ErrorAction SilentlyContinue }
    }

    Set-SessionRec $state $newId ([ordered]@{
        lane         = $laneName
        project_id   = $ProjectId
        status       = 'RUNNING'
        last_update  = ''
        evaluated_at = ''
        parent_id    = $PreviousSessionId
        brief_worker = $LaunchWorker
        work         = $work
        model        = $resolvedModel
        note         = "Launched by orchestrator at $nowLocal"
    })

    $warn = ''
    if ($PreviousSessionId) {
        $prevUpd = ''
        try {
            $pc = Get-ClaudeSession $ctx $PreviousSessionId
            $prevUpd = [string]$pc.state.updateTime
            Set-ClaudeArchived $ctx $PreviousSessionId @('handed-off')
        } catch {
            # e.g. Xel resumed it between the pre-check and now: keep it tracked, say so, never archive a live one
            $warn = "previous session $PreviousSessionId NOT archived: $($_.Exception.Message)"
        }
    }
    if ($PreviousSessionId -and -not $warn) {
        $oldRec = Get-SessionRec $state $PreviousSessionId
        Set-SessionRec $state $PreviousSessionId ([ordered]@{
            lane         = if ($oldRec -and (Get-SafeProp $oldRec 'lane')) { [string]$oldRec.lane } else { $laneName }
            project_id   = if ($oldRec -and (Get-SafeProp $oldRec 'project_id')) { [string]$oldRec.project_id } else { $ProjectId }
            status       = 'CLOSED'
            close_tag    = 'handed-off'
            next_id      = $newId
            last_update  = $prevUpd
            evaluated_at = "$nowLocal Europe/Sofia"
            note         = "Handed off to $newId"
        })
    }
    Save-State $state
    $prevOut = if ($warn) { '' } else { $PreviousSessionId }
    Write-Output "LAUNCHED OK | new_session=$newId | lane=$laneName | previous_archived=$prevOut"
    if ($warn) { Write-Output "WARN | $warn" }
    exit 0
}

# --- DEFAULT MODE: Track active & newly finished sessions ---
Test-ClaudeTransport $ctx
$list = @(Get-ClaudeSessions $ctx)
$ignoreSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($ig in @($state.ignore_ids)) { if ($ig) { [void]$ignoreSet.Add([string]$ig) } }
if ($selfId) { [void]$ignoreSet.Add($selfId) }

$running = New-Object 'System.Collections.Generic.List[object]'
$toEval  = New-Object 'System.Collections.Generic.List[object]'
$paused  = New-Object 'System.Collections.Generic.List[object]'
$waiting = New-Object 'System.Collections.Generic.List[object]'

foreach ($c in @($list)) {
    $cid = [string]$c.id
    if (-not $cid -or $ignoreSet.Contains($cid)) { continue }
    $summary = [string]$c.state.summary
    $runSt   = [string]$c.state.runState
    $updTime = [string]$c.state.updateTime
    $projId  = [string]$c.metadata.projectId
    $cTitle  = [string]$c.annotations.title
    if (-not $cTitle) { $cTitle = $summary }

    $rec = Get-SessionRec $state $cid
    $isBrief = ($summary -match '^# BRIEF v[45] \|')
    $isTracked = ($null -ne $rec)
    if (-not $isBrief -and -not $isTracked) { continue }

    $recLane = [string](Get-SafeProp $rec 'lane')
    $recStat = [string](Get-SafeProp $rec 'status')
    $recUpd  = [string](Get-SafeProp $rec 'last_update')
    $recEval = [string](Get-SafeProp $rec 'evaluated_at')
    $recNote = [string](Get-SafeProp $rec 'note')
    $recDec  = [string](Get-SafeProp $rec 'approved_decisions')

    $laneId = if ($recLane) { $recLane } elseif ($c.lane) { $c.lane } elseif ($summary -match '^# BRIEF v[45] \| ([^|\r\n]+)') { $Matches[1].Trim() } else { '' }

    if ($runSt -eq 'RUN_STATE_RUNNING') {
        # A paused session that Xel merely has open (claude -r / recent resume) stays PAUSED_HUMAN in the ledger:
        # when the holder exits, the unchanged-updateTime rule decides (new reply = wake, nothing new = stay paused).
        if (-not ($c.interactive -and $recStat -eq 'PAUSED_HUMAN')) {
            $entry = [ordered]@{
                lane         = $laneId
                project_id   = $projId
                status       = 'RUNNING'
                last_update  = $updTime
                evaluated_at = $recEval
                note         = if ($recNote) { $recNote } else { 'Active worker' }
            }
            if ($recDec) { $entry['approved_decisions'] = $recDec }
            Set-SessionRec $state $cid $entry
        }
        $how = switch ($c.how) {
            'interactive'     { 'held by an interactive claude -r'; break }
            'resumed'         { 'resumed transcript, held while active'; break }
            'orphaned-worker' { "orphaned worker pid $($c.workerPid) (host gone)"; break }
            'launch-pending'  { 'launch pending'; break }
            default           { "host pid $($c.hostPid)" }
        }
        $procNames = if ($c.interactive) { @() } else { @(Get-ClaudeLiveProcessNames $ctx $c) }
        $running.Add([pscustomobject]@{ Id=$cid; Lane=$laneId; ProjectId=$projId; Title=$cTitle; Updated=$updTime; How=$how; Pid=$c.hostPid; Interactive=$c.interactive; Procs=$procNames })
        continue
    }

    # Idle session: skip if already closed or paused at the exact same updateTime
    if ($rec -and $recStat -eq 'CLOSED' -and $recUpd -eq $updTime) { continue }
    if ($rec -and $recStat -eq 'PAUSED_HUMAN' -and $recUpd -eq $updTime) {
        $paused.Add([pscustomobject]@{ Id=$cid; Lane=$laneId; ProjectId=$projId; Title=$cTitle; Note=$recNote })
        continue
    }

    $handoffPath = if ($laneId) { Join-Path $Ops "lanes\$laneId\HANDOFF.md" } else { '' }
    $questPath   = if ($laneId) { Join-Path $Ops "lanes\$laneId\QUESTIONS.md" } else { '' }

    # Rig v2.2 "never pause a worker waiting on a background task while HANDOFF.md is missing": a headless worker's
    # claude -p exits at the end of its turn, but a lane-run runner it started (Win32_Process.Create, outside every
    # job) keeps running. While such a runner of THIS session is live and there is no HANDOFF.md, the session is
    # WAITING: not handed to the evaluator (which could only pause it, and would be re-run on it every tick), not
    # written to the ledger. When the runner ends it is evaluated as usual.
    $bg = @(Get-WaitingRunners $c)
    if ($bg.Count -gt 0) {
        $bgTxt = (@($bg | ForEach-Object { "lane-run $($_.Tag) $($_.Pid)" }) -join ', ')
        $waiting.Add([pscustomobject]@{ Id=$cid; Lane=$laneId; ProjectId=$projId; Title=$cTitle; Runners=$bgTxt; Procs=@($bg | ForEach-Object { "lane-run $($_.Tag) $($_.Pid)" }) })
        continue
    }
    # anything still running for this session that does not make it WAITING (unverified, past the cap, or with a
    # HANDOFF.md already) is named on its NEEDS_EVAL line, so the evaluator never pauses blind
    $bgAll = @(Get-CtLaneRunners $ctx $c.record)

    # Evaluation context: transcript + last worker message + HANDOFF.md / QUESTIONS.md
    $lm = Write-ClaudeLastMessageFile $ctx $c
    $toEval.Add([pscustomobject]@{
        Id          = $cid
        Lane        = $laneId
        ProjectId   = $projId
        Title       = $cTitle
        Updated     = $updTime
        PrevStatus  = if ($recStat) { $recStat } else { 'NEW_IDLE' }
        Transcript  = $c.transcript
        Handoff     = if ($handoffPath -and (Test-Path -LiteralPath $handoffPath)) { $handoffPath } else { '' }
        Questions   = if ($questPath -and (Test-Path -LiteralPath $questPath)) { $questPath } else { '' }
        Result      = "$($lm.Message.Subtype)/is_error=$($lm.Message.IsError)/exit=$($lm.Message.ExitCode)"
        LastMessage = $lm.Path
        Background  = (@($bgAll | ForEach-Object { "$(if ($_.Class -ne 'ours') { 'unverified ' })lane-run $($_.Tag) $($_.Pid)" }) -join ', ')
    })
}

Save-State $state

# Measured by recorded identity (host / orphaned worker / lane-run runners), never by assumption
$liveProcs = New-Object 'System.Collections.Generic.List[string]'
foreach ($r in $running) { foreach ($n in @($r.Procs)) { $liveProcs.Add("$n [$($r.Id.Substring(0, 8))]") } }
foreach ($wt in $waiting) { foreach ($n in @($wt.Procs)) { $liveProcs.Add("$n [$($wt.Id.Substring(0, 8))]") } }
$procLine = if ($liveProcs.Count -gt 0) {
    "PROCESSES: 0 stopped (none) | $($liveProcs.Count) left running (Claude mirror workers, operator-approved standing exception: $($liveProcs -join ', '))"
} else {
    'PROCESSES: 0 stopped (none) | 0 left running (0)'
}

$md = New-Object 'System.Collections.Generic.List[string]'
$md.Add("# AgentOps Session Orchestrator (Claude mirror)")
$md.Add("")
$md.Add("- **Tick:** $nowLocal Europe/Sofia | **Running:** $($running.Count) | **Needs Evaluation:** $($toEval.Count) | **Paused (Human):** $($paused.Count) | **Waiting (background run):** $($waiting.Count)")
$md.Add("")
if ($running.Count -gt 0) {
    $md.Add("## Running")
    foreach ($r in $running) { $md.Add("- ``$($r.Id)`` ($($r.Lane)) - $($r.Title) [$($r.How)]") }
    $md.Add("")
}
if ($waiting.Count -gt 0) {
    $md.Add("## Waiting (turn ended, no HANDOFF.md, its background lane-run still live)")
    foreach ($wt in $waiting) { $md.Add("- ``$($wt.Id)`` ($($wt.Lane)) - $($wt.Title) [$($wt.Runners)]") }
    $md.Add("")
}
if ($toEval.Count -gt 0) {
    $md.Add("## Needs Evaluation (Idle / Finished Turn)")
    foreach ($e in $toEval) { $md.Add("- ``$($e.Id)`` ($($e.Lane)) | project=``$($e.ProjectId)`` | prev=$($e.PrevStatus) | handoff=``$($e.Handoff)`` | last=``$($e.LastMessage)``") }
    $md.Add("")
}
if ($paused.Count -gt 0) {
    $md.Add("## Paused for Xel")
    foreach ($p in $paused) { $md.Add("- ``$($p.Id)`` ($($p.Lane)) - $($p.Note)") }
    $md.Add("")
}
$md.Add($procLine)
Write-CtText $StatusOut (($md -join "`r`n") + "`r`n")   # atomic replace

Write-Output "ORCH TICK OK | time=$nowLocal | running=$($running.Count) | needs_eval=$($toEval.Count) | paused=$($paused.Count) | waiting=$($waiting.Count)"
foreach ($r in $running) { Write-Output "  RUNNING    $($r.Id) | lane=$($r.Lane) | $($r.Title) | held=$($r.How)" }
foreach ($wt in $waiting) { Write-Output "  WAITING    $($wt.Id) | lane=$($wt.Lane) | no HANDOFF.md yet, background run live: $($wt.Runners)" }
foreach ($e in $toEval)  { Write-Output "  NEEDS_EVAL $($e.Id) | lane=$($e.Lane) | project=$($e.ProjectId) | handoff=$($e.Handoff) | transcript=$($e.Transcript) | result=$($e.Result) | last=$($e.LastMessage)$(if ($e.Background) { " | background_live=$($e.Background)" })" }
foreach ($p in $paused)  { Write-Output "  PAUSED     $($p.Id) | lane=$($p.Lane) | $($p.Note)" }
} finally {
    if ($script:GotLedgerMutex) { try { $script:LedgerMutex.ReleaseMutex() } catch {} }
    if ($script:LedgerMutex) { try { $script:LedgerMutex.Dispose() } catch {} }
}
exit 0
