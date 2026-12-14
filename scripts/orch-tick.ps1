param(
    [string]$StatePath  = 'C:\Users\ochak\agentops\orchestrator\state.json',
    [string]$StatusOut  = 'C:\Users\ochak\agentops\orchestrator\status.md',
    [string]$Ops        = 'C:\Users\ochak\agentops',
    [string]$CloseSession = '',
    [string]$CloseTag     = 'closed-done',
    [string]$LaunchWorker = '',
    [string]$ProjectId    = '',
    [string]$Title        = '',
    [string]$Model        = 'gemini-4-neon-medium',
    [string]$PreviousSessionId = '',
    [string]$MarkPaused   = '',
    [string]$PauseReason  = '',
    [int]$MaxCacheTokens  = 160000,
    [int]$MaxTurns        = 20,
    [switch]$AutoRotateSelf
)

# AgentOps Session Orchestrator v2 (track -> evaluate -> close OR next-turn-prompt per v5, nothing else).
# Uses Antigravity's documented ConversationService (ListConversations, GetConversation, CreateConversation, UpdateConversation).
# Windows PowerShell 5.1 & pwsh 7 compatible. ASCII-safe. Rule K compliant.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

$lsAddr = $env:ANTIGRAVITY_LS_ADDRESS
$csrf   = $env:ANTIGRAVITY_CSRF_TOKEN
$selfId = [string]$env:ANTIGRAVITY_CONVERSATION_ID
$hasApi = [bool]($lsAddr -and $csrf)
$nowLocal = Get-Date -Format 'yyyy-MM-dd HH:mm'

$orchDir = Split-Path -Parent $StatePath
if (-not (Test-Path -LiteralPath $orchDir)) { [void](New-Item -ItemType Directory -Force -Path $orchDir) }

$rigModePath = Join-Path $orchDir 'rig-mode.json'
if (-not $CloseSession -and -not $LaunchWorker -and -not $MarkPaused) {
    $rigOff = ($env:EFFTURBO_DISABLED -eq '1' -or $env:EFFTURBO_MODE -eq 'off')
    $rigWhy = if ($rigOff) { 'env override' } else { '' }
    if (-not $rigOff -and (Test-Path -LiteralPath $rigModePath -PathType Leaf)) {
        try {
            $rm = Get-Content -LiteralPath $rigModePath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($rm.enabled -eq $false) { $rigOff = $true; $rigWhy = [string]$rm.reason }
        } catch {}
    }
    if ($rigOff) {
        Write-Output "ORCH PAUSED (RIG_MODE=OFF) | time=$nowLocal | reason=$rigWhy | re-enable: scripts\rig-toggle.ps1 -Action on"
        exit 0
    }
}

function Invoke-ConvApi {
    param([string]$Method, [hashtable]$Body)
    if (-not $hasApi) { throw "ConversationService unavailable (ANTIGRAVITY_LS_ADDRESS / ANTIGRAVITY_CSRF_TOKEN not set)" }
    $uri = "http://$lsAddr/product.v1.ConversationService/$Method"
    $headers = @{
        'Content-Type' = 'application/json'
        'Connect-Protocol-Version' = '1'
        'x-antigravity-csrf-token' = $csrf
    }
    $json = $Body | ConvertTo-Json -Depth 8 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    return Invoke-RestMethod -Uri $uri -Method Post -Headers $headers -Body $bytes -TimeoutSec 10
}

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
        return (Get-Content -LiteralPath $StatePath -Raw -Encoding UTF8 | ConvertFrom-Json)
    }
    return [pscustomobject]@{
        schema     = 'agentops-orch-state/2'
        updated_at = "$nowLocal Europe/Sofia"
        max_concurrent = 2
        ignore_ids = @()
        sessions   = @{}
    }
}

function Write-AtomicUtf8([string]$TargetPath, [string]$Content) {
    $tmp = "$TargetPath.tmp.$PID." + [guid]::NewGuid().ToString('N').Substring(0, 8)
    [System.IO.File]::WriteAllText($tmp, $Content, $utf8NoBom)
    if (Test-Path -LiteralPath $TargetPath) {
        [System.IO.File]::Replace($tmp, $TargetPath, $null)
    } else {
        [System.IO.File]::Move($tmp, $TargetPath)
    }
}

function Save-State($st) {
    $st.updated_at = "$nowLocal Europe/Sofia"
    Write-AtomicUtf8 $StatePath (($st | ConvertTo-Json -Depth 10) + "`r`n")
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

function Get-LaneProgressInfo([string]$OpsRoot, [string]$LaneId) {
    $info = [ordered]@{
        LastLine = ''
        Elapsed  = ''
        Project  = ''
        Work     = ''
    }
    if (-not $LaneId) { return $info }
    $laneDir = Join-Path $OpsRoot "lanes\$LaneId"
    $stageJson = Join-Path $laneDir 'STAGE.json'
    $stagedAt = ''
    if (Test-Path -LiteralPath $stageJson -PathType Leaf) {
        try {
            $sj = Get-Content -LiteralPath $stageJson -Raw -Encoding UTF8 | ConvertFrom-Json
            $info.Project = [string](Get-SafeProp $sj 'project')
            $info.Work    = [string](Get-SafeProp $sj 'work')
            $stagedAt     = [string](Get-SafeProp $sj 'staged_at')
        } catch {}
    }
    $progPath = Join-Path $laneDir 'PROGRESS.log'
    $firstLine = ''
    if (Test-Path -LiteralPath $progPath -PathType Leaf) {
        try {
            $lines = @(Get-Content -LiteralPath $progPath -Encoding UTF8 | Where-Object { $_ -and $_.Trim().Length -gt 0 })
            if ($lines.Count -gt 0) {
                $firstLine = $lines[0].Trim()
                $last = $lines[$lines.Count - 1].Trim()
                if ($last.Length -gt 120) { $last = $last.Substring(0, 117) + '...' }
                $info.LastLine = $last
            }
        } catch {}
    }
    $startDt = $null
    if ($stagedAt -match '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}') {
        try { $startDt = [datetime]::ParseExact($Matches[0], 'yyyy-MM-dd HH:mm', $null) } catch {}
    } elseif ($firstLine -match '(\d{2}:\d{2})') {
        try {
            $today = (Get-Date).ToString('yyyy-MM-dd')
            $startDt = [datetime]::ParseExact("$today $($Matches[1])", 'yyyy-MM-dd HH:mm', $null)
        } catch {}
    }
    if ($null -ne $startDt) {
        $mins = [int][math]::Max(0, [math]::Floor(((Get-Date) - $startDt).TotalMinutes))
        $info.Elapsed = "${mins}m"
    }
    return $info
}

function Get-PipelineName([string]$LaneId) {
    if (-not $LaneId) { return 'other' }
    if ($LaneId -match '^(.*)-t\d+[a-z]*-[^-]+$') { return $Matches[1] }
    if ($LaneId -match '^(.*)-t\d+[a-z]*$') { return $Matches[1] }
    return $LaneId
}

$state = Load-State

# --- ACTION MODE 1: Close & archive a finished conversation ---
if ($CloseSession) {
    $null = Invoke-ConvApi -Method 'UpdateConversation' -Body @{
        conversationId = $CloseSession
        annotations    = @{ archived = $true; tags = @($CloseTag) }
    }
    $rec = Get-SessionRec $state $CloseSession
    $upd = ''
    try {
        $c = Invoke-ConvApi -Method 'GetConversation' -Body @{ conversationId = $CloseSession }
        if ($c -and $c.state) { $upd = [string]$c.state.updateTime }
    } catch {}
    Set-SessionRec $state $CloseSession ([ordered]@{
        lane          = if ($rec -and $rec.lane) { [string]$rec.lane } else { '' }
        project_id    = if ($rec -and $rec.project_id) { [string]$rec.project_id } else { '' }
        status        = 'CLOSED'
        close_tag     = $CloseTag
        last_update   = $upd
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
    $upd = ''
    try {
        $c = Invoke-ConvApi -Method 'GetConversation' -Body @{ conversationId = $MarkPaused }
        if ($c -and $c.state) { $upd = [string]$c.state.updateTime }
    } catch {}
    Set-SessionRec $state $MarkPaused ([ordered]@{
        lane          = if ($rec -and $rec.lane) { [string]$rec.lane } else { '' }
        project_id    = if ($rec -and $rec.project_id) { [string]$rec.project_id } else { '' }
        status        = 'PAUSED_HUMAN'
        last_update   = $upd
        evaluated_at  = "$nowLocal Europe/Sofia"
        note          = if ($PauseReason) { $PauseReason } else { 'Waiting for Xel decision' }
    })
    Save-State $state
    Write-Output "PAUSED OK | session=$MarkPaused | reason=$PauseReason"
    exit 0
}

# --- ACTION MODE 3: Launch v5+semantic-gated next turn and archive previous session ---
if ($LaunchWorker) {
    if (-not (Test-Path -LiteralPath $LaunchWorker -PathType Leaf)) {
        throw "Worker brief not found: $LaunchWorker"
    }
    # Mandatory v5 CANON (-NoEmit) + SEMANTIC gate check before launching
    $cOut = & (Join-Path $Ops 'briefs\check-brief-v5.ps1') $LaunchWorker -NoEmit 2>&1
    if ($LASTEXITCODE -ne 0) { throw "CANON v5 FAIL on ${LaunchWorker}: $($cOut -join '; ')" }
    $sOut = & (Join-Path $Ops 'briefs\check-brief-semantic.ps1') $LaunchWorker 2>&1
    if ($LASTEXITCODE -ne 0) { throw "SEMANTIC FAIL on ${LaunchWorker}: $($sOut -join '; ')" }

    $promptText = [System.IO.File]::ReadAllText($LaunchWorker, [System.Text.Encoding]::UTF8)
    $laneName = ''
    if ($promptText -match '(?m)^# BRIEF v5 \| ([^|\r\n]+) \| turn (\d+) \| ([A-Z]+)') {
        $laneName = $Matches[1].Trim()
        if (-not $Title) { $Title = "$laneName | turn $($Matches[2]) | $($Matches[3])" }
    }
    if (-not $Title) { $Title = [System.IO.Path]::GetFileNameWithoutExtension($LaunchWorker) }

    $req = @{
        title  = $Title
        model  = $Model
        tags   = @('orchestrated', 'v5')
        prompt = @(@{ text = $promptText })
    }
    if ($ProjectId) { $req['projectId'] = $ProjectId }
    $created = Invoke-ConvApi -Method 'CreateConversation' -Body $req
    $newId = if ($created -and $created.conversation -and $created.conversation.id) { [string]$created.conversation.id } else { '' }
    if (-not $newId) { throw "CreateConversation returned no conversation ID" }

    Set-SessionRec $state $newId ([ordered]@{
        lane         = $laneName
        project_id   = $ProjectId
        status       = 'RUNNING'
        last_update  = ''
        evaluated_at = ''
        parent_id    = $PreviousSessionId
        brief_worker = $LaunchWorker
        note         = "Launched by orchestrator at $nowLocal"
    })

    if ($PreviousSessionId) {
        try {
            $null = Invoke-ConvApi -Method 'UpdateConversation' -Body @{
                conversationId = $PreviousSessionId
                annotations    = @{ archived = $true; tags = @('handed-off') }
            }
        } catch {}
        $oldRec = Get-SessionRec $state $PreviousSessionId
        Set-SessionRec $state $PreviousSessionId ([ordered]@{
            lane         = if ($oldRec -and $oldRec.lane) { [string]$oldRec.lane } else { $laneName }
            project_id   = $ProjectId
            status       = 'CLOSED'
            close_tag    = 'handed-off'
            next_id      = $newId
            evaluated_at = "$nowLocal Europe/Sofia"
            note         = "Handed off to $newId"
        })
    }
    Save-State $state
    Write-Output "LAUNCHED OK | new_session=$newId | lane=$laneName | previous_archived=$PreviousSessionId"
    exit 0
}

# --- DEFAULT MODE: Track active & newly finished sessions ---
$list = Invoke-ConvApi -Method 'ListConversations' -Body @{ pageSize = 25; includeArchived = $false }
$ignoreSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($ig in @($state.ignore_ids)) { if ($ig) { [void]$ignoreSet.Add([string]$ig) } }
if ($selfId) { [void]$ignoreSet.Add($selfId) }

$running = New-Object 'System.Collections.Generic.List[object]'
$toEval  = New-Object 'System.Collections.Generic.List[object]'
$paused  = New-Object 'System.Collections.Generic.List[object]'

foreach ($c in @($list.conversations)) {
    $cid = [string](Get-SafeProp $c 'id')
    if (-not $cid -or $ignoreSet.Contains($cid)) { continue }
    $summary = [string](Get-SafeProp $c 'state.summary')
    $runSt   = [string](Get-SafeProp $c 'state.runState')
    $updTime = [string](Get-SafeProp $c 'state.updateTime')
    $projId  = [string](Get-SafeProp $c 'metadata.projectId')
    $cTitle  = [string](Get-SafeProp $c 'annotations.title')
    if (-not $cTitle) { $cTitle = $summary }

    $rec = Get-SessionRec $state $cid
    $isBrief = ($summary -match '(?m)^# BRIEF v[45] \|') -or ($summary -match '^# AGENTOPS WORKER v5\.1') -or ($cTitle -match '\| turn \d+ \|')
    $isTracked = ($null -ne $rec)
    if (-not $isBrief -and -not $isTracked) { continue }

    $recLane = [string](Get-SafeProp $rec 'lane')
    $recStat = [string](Get-SafeProp $rec 'status')
    $recUpd  = [string](Get-SafeProp $rec 'last_update')
    $recEval = [string](Get-SafeProp $rec 'evaluated_at')
    $recNote = [string](Get-SafeProp $rec 'note')
    $recDec  = [string](Get-SafeProp $rec 'approved_decisions')

    $laneId = if ($recLane) { $recLane }
              elseif ($summary -match '(?m)^# BRIEF v[45] \| ([^|\r\n]+)') { $Matches[1].Trim() }
              elseif ($cTitle -match '^([^|\r\n]+) \| turn \d+ \|') { $Matches[1].Trim() }
              else { '' }

    if ($runSt -eq 'RUN_STATE_RUNNING') {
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
        $running.Add([pscustomobject]@{ Id=$cid; Lane=$laneId; ProjectId=$projId; Title=$cTitle; Updated=$updTime })
        continue
    }

    # Idle session: skip if already closed or paused at the exact same updateTime
    if ($rec -and $recStat -eq 'CLOSED' -and $recUpd -eq $updTime) { continue }
    if ($rec -and $recStat -eq 'PAUSED_HUMAN' -and $recUpd -eq $updTime) {
        $paused.Add([pscustomobject]@{ Id=$cid; Lane=$laneId; ProjectId=$projId; Title=$cTitle; Note=$recNote })
        continue
    }

    # Check transcript tail + HANDOFF.md for evaluation context
    $trPath = "C:\Users\ochak\.gemini\antigravity\brain\$cid\.system_generated\logs\transcript.jsonl"
    $handoffPath = if ($laneId) { Join-Path $Ops "lanes\$laneId\HANDOFF.md" } else { '' }
    $questPath   = if ($laneId) { Join-Path $Ops "lanes\$laneId\QUESTIONS.md" } else { '' }
    $toEval.Add([pscustomobject]@{
        Id          = $cid
        Lane        = $laneId
        ProjectId   = $projId
        Title       = $cTitle
        Updated     = $updTime
        PrevStatus  = if ($recStat) { $recStat } else { 'NEW_IDLE' }
        Transcript  = if (Test-Path -LiteralPath $trPath) { $trPath } else { '' }
        Handoff     = if ($handoffPath -and (Test-Path -LiteralPath $handoffPath)) { $handoffPath } else { '' }
        Questions   = if ($questPath -and (Test-Path -LiteralPath $questPath)) { $questPath } else { '' }
    })
}

Save-State $state

$evalById = @{}
foreach ($e in $toEval) { $evalById[$e.Id] = $e }
$runById = @{}
foreach ($r in $running) { $runById[$r.Id] = $r }
$pauseById = @{}
foreach ($p in $paused) { $pauseById[$p.Id] = $p }

$md = New-Object 'System.Collections.Generic.List[string]'
$md.Add("# AgentOps Session Orchestrator — Mission Control")
$md.Add("")
$md.Add("- **Tick:** $nowLocal Europe/Sofia | **Running:** $($running.Count) | **Needs Evaluation:** $($toEval.Count) | **Paused (Human):** $($paused.Count)")
$md.Add("")

# Block 1: ACTION NEEDED FROM XEL (always top!)
$md.Add("## ACTION NEEDED FROM XEL")
if ($paused.Count -gt 0) {
    foreach ($p in $paused) { $md.Add("- [!] **$($p.Lane)** (``$($p.Id.Substring(0,8))``) — $($p.Note)") }
} else {
    $md.Add("- (none -- all active pipelines rolling automatically)")
}
$md.Add("")

# Block 2: PIPELINE PROGRESS (grouped per pipeline from state.json + latest git commits)
$md.Add("## PIPELINE PROGRESS")
$pipeOrder = New-Object 'System.Collections.Generic.List[string]'
$pipeItems = @{}
if ($state.sessions) {
    foreach ($sp in $state.sessions.PSObject.Properties) {
        $sid  = [string]$sp.Name
        $srec = $sp.Value
        $slane = [string](Get-SafeProp $srec 'lane')
        if (-not $slane) { continue }
        $pname = Get-PipelineName $slane
        if (-not $pipeItems.ContainsKey($pname)) {
            $pipeOrder.Add($pname)
            $pipeItems[$pname] = New-Object 'System.Collections.Generic.List[object]'
        }
        $pipeItems[$pname].Add([pscustomobject]@{ Id=$sid; Lane=$slane; Rec=$srec })
    }
}
if ($pipeOrder.Count -eq 0) {
    $md.Add("- (no tracked pipelines yet)")
} else {
    foreach ($pname in $pipeOrder) {
        $items = $pipeItems[$pname]
        $doneCnt = @($items | Where-Object { [string](Get-SafeProp $_.Rec 'status') -eq 'CLOSED' }).Count
        $shippedCnt = @($items | Where-Object { [string](Get-SafeProp $_.Rec 'close_tag') -eq 'closed-shipped' }).Count
        $lastWork = ''
        for ($idx = $items.Count - 1; $idx -ge 0; $idx--) {
            $li = Get-LaneProgressInfo $Ops $items[$idx].Lane
            if ($li.Work) { $lastWork = $li.Work; break }
        }
        $headLine = ''
        if ($lastWork -and (Test-Path -LiteralPath $lastWork -PathType Container)) {
            try {
                $gl = @(git -C $lastWork log -n 1 --format='%h %s' 2>$null)
                if ($LASTEXITCODE -eq 0 -and $gl.Count -gt 0) { $headLine = " | HEAD ``$($gl[0])``" }
            } catch {}
        }
        $shipBadge = if ($shippedCnt -gt 0) { " — **SHIPPED LIVE**" } else { "" }
        $md.Add("### $pname ($doneCnt/$($items.Count) turns done$shipBadge)$headLine")
        foreach ($it in $items) {
            $sid   = $it.Id
            $slane = $it.Lane
            $srec  = $it.Rec
            $stVal = [string](Get-SafeProp $srec 'status')
            $ctag  = [string](Get-SafeProp $srec 'close_tag')
            $snote = [string](Get-SafeProp $srec 'note')
            $pinfo = Get-LaneProgressInfo $Ops $slane
            if ($evalById.ContainsKey($sid)) {
                $elStr = if ($pinfo.Elapsed) { "$($pinfo.Elapsed) | " } else { '' }
                $act   = if ($pinfo.LastLine) { $pinfo.LastLine } else { 'awaiting orchestrator evaluation' }
                $md.Add("- [?] **$slane** (``$($sid.Substring(0,8))``) — ${elStr}$act")
            } elseif ($runById.ContainsKey($sid)) {
                $elStr = if ($pinfo.Elapsed) { "$($pinfo.Elapsed) | " } else { '' }
                $act   = if ($pinfo.LastLine) { $pinfo.LastLine } else { 'started; reading brief' }
                $md.Add("- [>] **$slane** (``$($sid.Substring(0,8))``) — running ${elStr}last: ``$act``")
            } elseif ($pauseById.ContainsKey($sid) -or $stVal -eq 'PAUSED_HUMAN') {
                $md.Add("- [!] **$slane** (``$($sid.Substring(0,8))``) — PAUSED: $snote")
            } elseif ($stVal -eq 'CLOSED') {
                $tagTxt = if ($ctag -eq 'closed-shipped') { 'shipped live' } elseif ($ctag) { $ctag } else { 'done' }
                $md.Add("- [x] **$slane** ($tagTxt)")
            } else {
                $md.Add("- [ ] **$slane** ($stVal)")
            }
        }
        $md.Add("")
    }
}

# Block 3: LIVE WORKERS (right now)
$md.Add("## LIVE WORKERS")
if ($running.Count -gt 0) {
    foreach ($r in $running) {
        $pinfo = Get-LaneProgressInfo $Ops $r.Lane
        $elStr = if ($pinfo.Elapsed) { "$($pinfo.Elapsed) elapsed" } else { 'running' }
        $act   = if ($pinfo.LastLine) { $pinfo.LastLine } else { $r.Title }
        $md.Add("- ``$($r.Id.Substring(0,8))`` | **$($r.Lane)** ($elStr) | ``$act``")
    }
} elseif ($toEval.Count -gt 0) {
    foreach ($e in $toEval) {
        $pinfo = Get-LaneProgressInfo $Ops $e.Lane
        $act   = if ($pinfo.LastLine) { $pinfo.LastLine } else { "HANDOFF=$([bool]$e.Handoff)" }
        $md.Add("- ``$($e.Id.Substring(0,8))`` | **$($e.Lane)** (ready for eval) | ``$act``")
    }
} else {
    $md.Add("- (none active)")
}
$md.Add("")
$md.Add("PROCESSES: 0 stopped (none) | 0 left running (0)")
$boardText = ($md -join "`r`n") + "`r`n"
Write-AtomicUtf8 $StatusOut $boardText

Write-Output "ORCH TICK OK | time=$nowLocal | running=$($running.Count) | needs_eval=$($toEval.Count) | paused=$($paused.Count)"
foreach ($r in $running) { Write-Output "  RUNNING    $($r.Id) | lane=$($r.Lane) | $($r.Title)" }
foreach ($e in $toEval)  { Write-Output "  NEEDS_EVAL $($e.Id) | lane=$($e.Lane) | project=$($e.ProjectId) | handoff=$($e.Handoff) | transcript=$($e.Transcript)" }
foreach ($p in $paused)  { Write-Output "  PAUSED     $($p.Id) | lane=$($p.Lane) | $($p.Note)" }
Write-Output "--- MISSION CONTROL BOARD ---"
Write-Output $boardText.TrimEnd("`r", "`n")

# Auto-rotate orchestrator conversation before KV cache snowballs (opt-in -AutoRotateSelf from sidecar.json ONLY, never manual runs)
if ($selfId -and $AutoRotateSelf -and $toEval.Count -eq 0) {
    $selfTr = "C:\Users\ochak\.gemini\antigravity\brain\$selfId\.system_generated\logs\transcript.jsonl"
    if (Test-Path -LiteralPath $selfTr -PathType Leaf) {
        $selfCalls = 0
        $lastCache = 0L
        foreach ($ln in [System.IO.File]::ReadLines($selfTr)) {
            if ($ln.IndexOf('"PLANNER_RESPONSE"', [System.StringComparison]::Ordinal) -lt 0) { continue }
            $selfCalls++
            if ($ln -match '"cache_read_tokens"\s*:\s*(\d+)') { $lastCache = [long]$Matches[1] }
        }
        if ($selfCalls -ge $MaxTurns -or $lastCache -ge $MaxCacheTokens) {
            try {
                $null = Invoke-ConvApi -Method 'UpdateConversation' -Body @{
                    conversationId = $selfId
                    annotations    = @{ archived = $true; tags = @('orch-rotated') }
                }
                if (-not $ignoreSet.Contains($selfId)) {
                    $igArr = New-Object 'System.Collections.Generic.List[string]'
                    foreach ($x in @($state.ignore_ids)) { if ($x) { $igArr.Add([string]$x) } }
                    $igArr.Add($selfId)
                    while ($igArr.Count -gt 40) { $igArr.RemoveAt(0) }
                    $state.ignore_ids = @($igArr)
                    Save-State $state
                }
                Write-Output "ORCH ROTATED | self=$selfId | calls=$selfCalls | cache_read=$lastCache | next=fresh-conversation"
            } catch {
                Write-Output "ORCH ROTATE SKIP | err=$($_.Exception.Message)"
            }
        }
    }
}
exit 0
