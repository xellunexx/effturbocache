param(
    [string]$Ops       = 'C:\Users\ochak\agentops',
    [string]$Config    = '',
    [string]$StatePath = '',
    [string]$StatusOut = '',
    [switch]$TickOnly,
    [switch]$DryRun,
    [switch]$ReuseEvaluator,
    [int]$MaxContextTokens = 160000,
    [int]$MaxTurns = 20
)
# claude-orch-run.ps1 - scheduled entrypoint of the AgentOps v5 Claude mirror orchestrator
# (replaces orchestrator\antigravity-sidecar.json: "builtin schedule" + agentapi new-conversation).
#   1. runs claude-orch-tick.ps1 (plain PowerShell, 0 tokens; child, timeout tick_timeout_minutes);
#   2. needs_eval=0 -> logs and exits;
#   3. otherwise runs ONE foreground, budget-capped headless `claude -p` evaluator with
#      orchestrator\claude-orch-prompt.md + this tick's output, waits for it (timeout -> taskkill /T, Rule K).
# Every child (tick, evaluator and everything the evaluator starts) is in a kill-on-close job object: if this
# script dies for any reason (Task Scheduler time limit, crash, taskkill), the OS kills them too (Rule K).
# Mirror workers the evaluator launches go through Win32_Process.Create on purpose (they outlive the run; the
# operator-approved standing exception) and are reported, measured, in the PROCESSES line.
# -TickOnly: never start the evaluator. -DryRun: print the evaluator command line instead of running it.
# -ReuseEvaluator (opt-in, Rig v2.2; only the scheduled task installed with claude-orch-schedule.ps1 -ReuseEvaluator
# passes it): continue the run's OWN previous evaluator session (claude -p --resume, prompt = only the new tick
# output) so its cached prefix stays warm between 3-minute ticks, and rotate to a fresh session once that session
# reached -MaxTurns evaluator runs (20) or its last call's context reached -MaxContextTokens (160000 = input +
# cache write + cache read). State: <orchestrator>\claude-orch-runs\evaluator-session.json, written only with the
# flag. Rotation only stops resuming the old id; it never closes, archives or touches any other session (manual
# callers, Xel's sessions and mirror workers included). A failed or killed evaluator run is never resumed.
# A mutex keyed by the ledger path stops overlapping runs (Task Scheduler also uses MultipleInstances=IgnoreNew).
# Log: <orchestrator>\claude-orch-runs\<yyyy-MM-dd>.log (+ <evalId>.prompt.md / .result.json / .stderr.txt).
# Exit: 0 ok / skipped | 1 tick failed, evaluator failed or timed out.
# Windows PowerShell 5.1 & pwsh 7 compatible. ASCII only.

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_claude-transport.ps1')

if (-not $StatePath) { $StatePath = Join-Path $Ops 'orchestrator\claude-state.json' }
if (-not $StatusOut) { $StatusOut = Join-Path $Ops 'orchestrator\claude-status.md' }
if (-not $Config)    { $Config    = Join-Path $Ops 'orchestrator\claude-mirror.json' }
$ctx = New-ClaudeCtx -ConfigPath $Config -StatePath $StatePath -Ops $Ops
$runDir = Join-Path $ctx.OrchDir 'claude-orch-runs'
if (-not (Test-Path -LiteralPath $runDir)) { [void](New-Item -ItemType Directory -Force -Path $runDir) }
$logPath = Join-Path $runDir ((Get-Date -Format 'yyyy-MM-dd') + '.log')
$script:RunExit = 0
$script:RunStartTicks = [DateTime]::UtcNow.Ticks

function Write-RunLog([string]$Msg) {
    $line = '[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + "] [$PID] $Msg"
    [System.IO.File]::AppendAllText($logPath, $line + "`r`n", $script:ClaudeUtf8NoBom)
}

function Start-JobbedChild([string]$Exe, [string]$ArgLine, [string]$Cwd, [string]$In, [string]$Out, [string]$Err) {
    Initialize-CtJobType   # pre-compile C# Job helper BEFORE Start-Process
    $p = @{ FilePath = $Exe; ArgumentList = $ArgLine; WorkingDirectory = $Cwd; RedirectStandardOutput = $Out; RedirectStandardError = $Err; WindowStyle = 'Hidden'; PassThru = $true }
    if ($In) { $p['RedirectStandardInput'] = $In }
    $proc = Start-Process @p
    $null = $proc.Handle   # PS 5.1: keeps ExitCode readable after exit
    try {
        $null = New-CtKillOnCloseJob $proc
    } catch {
        $jobErr = $_.Exception.Message
        if ($proc.HasExited -and $env:AGENTOPS_FAULT_JOB_FAIL -ne '1') {
            Write-RunLog ("NOTE child pid $($proc.Id) already exited before job assign")
            return $proc
        }
        $killOk = $false
        for ($a = 0; $a -lt 2; $a++) {
            if ($proc.HasExited) { $killOk = $true; break }
            $null = Invoke-CtTaskkill $proc.Id
            if ($proc.WaitForExit(5000)) { $killOk = $true; break }
        }
        $killState = if ($killOk -or $proc.HasExited) { 'child_killed=true' } else { 'child_killed=FALSE_STILL_ALIVE' }
        Write-RunLog ("FATAL fail-closed kill-on-close job failed for pid $($proc.Id): $jobErr ($killState)")
        throw "fail-closed: kill-on-close job failed for pid $($proc.Id): $jobErr ($killState)"
    }
    return $proc
}

function Stop-RunChild([System.Diagnostics.Process]$Proc, [string]$Label) {
    # taskkill /T through the safe helper, confirmed by the process actually exiting (retry once)
    for ($a = 0; $a -lt 2; $a++) {
        if ($Proc.HasExited) { break }
        $null = Invoke-CtTaskkill $Proc.Id
        if ($Proc.WaitForExit(10000)) { break }
    }
    if ($Proc.HasExited) { return $Label }
    $script:RunExit = 1
    return "$Label - STILL ALIVE after 2 taskkill attempts"
}

function Get-RunLaunchedProcs {
    # Measured: mirror workers launched since this run started that are alive now (standing exception)
    $names = New-Object 'System.Collections.Generic.List[string]'
    foreach ($c in @(Get-ClaudeSessions $ctx)) {
        if ([long](Get-CtProp $c.record 'launched_ticks' 0) -lt $script:RunStartTicks) { continue }
        foreach ($n in @(Get-ClaudeLiveProcessNames $ctx $c)) { $names.Add("$n [$($c.id.Substring(0, 8))]") }
    }
    return @($names)
}

function Write-ProcLine([string[]]$Stopped) {
    $st = @($Stopped | Where-Object { $_ })
    $left = @(Get-RunLaunchedProcs)
    $stTxt = if ($st.Count) { $st -join ', ' } else { 'none' }
    $lTxt = if ($left.Count) { 'Claude mirror workers, operator-approved standing exception: ' + ($left -join ', ') } else { '0' }
    Write-Output "PROCESSES: $($st.Count) stopped ($stTxt) | $($left.Count) left running ($lTxt)"
}

function Invoke-ClaudeOrchRun {
    $ps51 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $tick = Join-Path $PSScriptRoot 'claude-orch-tick.ps1'
    $tickId = [guid]::NewGuid().ToString('N').Substring(0, 12)
    $tickOutFile = Join-Path $runDir "tick-$tickId.out.txt"
    $tickErrFile = Join-Path $runDir "tick-$tickId.err.txt"
    $tickTimeout = [double](Get-CtProp $ctx.Config 'tick_timeout_minutes' 5)
    $tickArgs = ConvertTo-CtArgLine @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $tick, '-Ops', $Ops, '-Config', $Config, '-StatePath', $StatePath, '-StatusOut', $StatusOut)
    $tp = Start-JobbedChild $ps51 $tickArgs $Ops '' $tickOutFile $tickErrFile
    $tickStopped = ''
    if (-not $tp.WaitForExit([int]($tickTimeout * 60 * 1000))) {
        $tickStopped = Stop-RunChild $tp "tick powershell pid $($tp.Id) (timeout ${tickTimeout}m)"
    }
    $tickExit = if ($tickStopped) { 124 } else { $tp.ExitCode }
    $tickOut = @(((Read-CtText $tickOutFile) + (Read-CtText $tickErrFile)) -split "`r?`n" | Where-Object { $_ -ne '' })
    Remove-Item -LiteralPath $tickOutFile, $tickErrFile -Force -ErrorAction SilentlyContinue
    Write-RunLog ("tick exit=$tickExit`r`n    " + ($tickOut -join "`r`n    "))
    if ($tickExit -ne 0) {
        Write-Output "CLAUDE ORCH RUN FAIL | tick exit=$tickExit"
        $tickOut | ForEach-Object { Write-Output "  $_" }
        Write-ProcLine @($tickStopped)
        $script:RunExit = 1
        return
    }
    $head = @($tickOut | Where-Object { $_ -match '^ORCH TICK OK' }) | Select-Object -First 1
    $needs = 0
    if ($head -and ($head -match 'needs_eval=(\d+)')) { $needs = [int]$Matches[1] }
    if ($needs -eq 0 -or $TickOnly) {
        Write-Output "CLAUDE ORCH RUN OK | needs_eval=$needs | evaluator=none"
        $tickOut | ForEach-Object { Write-Output "  $_" }
        Write-ProcLine @()
        return
    }

    # --- evaluator: one headless claude -p turn, foreground, budget-capped ---
    Test-ClaudeTransport $ctx
    $e = Get-CtProp $ctx.Config 'evaluator' $null
    $promptRel = [string](Get-CtProp $e 'prompt_file' 'orchestrator\claude-orch-prompt.md')
    $promptSrc = if ([System.IO.Path]::IsPathRooted($promptRel)) { $promptRel } else { Join-Path $Ops $promptRel }
    # Opt-in reuse (-ReuseEvaluator): resume the run's own previous evaluator session while it is under both caps
    $sessFile = Join-Path $runDir 'evaluator-session.json'
    $resume = $false
    $prevRuns = 0
    # A resumed run never re-reads the prompt, so the session is bound to the exact instructions it started with:
    # the prompt file and the evaluator config section (model, permission args, allow/deny lists)
    $instrSha = ''
    if ($ReuseEvaluator) {
        $ib = [System.Text.Encoding]::UTF8.GetBytes((Read-CtText $promptSrc) + "`n" + ((Get-CtProp $ctx.Config 'evaluator' $null) | ConvertTo-Json -Depth 8 -Compress))
        $instrSha = [System.BitConverter]::ToString(([System.Security.Cryptography.SHA256]::Create()).ComputeHash($ib)).Replace('-', '').ToLowerInvariant()
    }
    $evalId = [guid]::NewGuid().ToString()
    if ($ReuseEvaluator) {
        $es = $null
        try { $es = Read-CtJson $sessFile } catch { $es = $null }
        $esId = [string](Get-CtProp $es 'session_id' '')
        if ($null -ne $es) {
            $esRuns = [long]0; $esCtx = [long]0
            $okRuns = [long]::TryParse([string](Get-CtProp $es 'runs' ''), [ref]$esRuns)
            $okCtx = [long]::TryParse([string](Get-CtProp $es 'last_context_tokens' ''), [ref]$esCtx)
            $why = ''
            if ($esId -notmatch '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z' -or -not $okRuns -or -not $okCtx -or $esRuns -lt 1 -or $esCtx -lt 0) {
                $why = 'unreadable reuse state'   # never a throw: a bad file must not stop every later run
            }
            elseif ($esRuns -ge $MaxTurns) { $why = "turns ($esRuns >= $MaxTurns)" }
            elseif ($esCtx -ge $MaxContextTokens) { $why = "context ($esCtx >= $MaxContextTokens tokens)" }
            elseif ([string](Get-CtProp $es 'instructions_sha256' '') -cne $instrSha) { $why = 'prompt or evaluator config changed' }
            elseif (-not (Get-ClaudeTranscriptPath $ctx $esId $Ops)) { $why = 'no transcript of the previous evaluator session' }
            if ($why) {
                $rot = "ORCH ROTATED | prev=$esId | runs=$esRuns | context=$esCtx | reason=$why | next=fresh-session"
                if ($DryRun) {
                    Write-Output "$rot | dry-run: state kept"   # a dry run never changes the reuse state
                } else {
                    Write-RunLog $rot
                    Write-Output $rot
                    Remove-Item -LiteralPath $sessFile -Force -ErrorAction SilentlyContinue
                }
            } else {
                $resume = $true; $evalId = $esId; $prevRuns = $esRuns
            }
        }
    }
    $fileId = if ($resume) { "$evalId.r$($prevRuns + 1)" } else { $evalId }
    $promptFile = Join-Path $runDir "$fileId.prompt.md"
    $outFile    = Join-Path $runDir "$fileId.result.json"
    $errFile    = Join-Path $runDir "$fileId.stderr.txt"
    $fence = '```'
    $tickBlock = "## Tick output (this run, $(Get-Date -Format 'yyyy-MM-dd HH:mm') Europe/Sofia)`r`n`r`n$fence`r`n" + ($tickOut -join "`r`n") + "`r`n$fence`r`n"
    $promptBody = if ($resume) {
        # The instructions are already this session's first prompt (the cached prefix); a resumed run sends only the tick
        "Next scheduled tick of the AgentOps Claude mirror. Same instructions, boundary and hard limits as the first prompt of this session (orchestrator\claude-orch-prompt.md); evaluate ONLY the sessions in the tick output below, then end with the Rule K PROCESSES line.`r`n`r`n" + $tickBlock
    } else {
        (Read-CtText $promptSrc) + "`r`n`r`n" + $tickBlock
    }
    Write-CtText $promptFile $promptBody

    $argv = Get-ClaudeEvaluatorArgv $ctx $evalId -Resume:$resume
    $argLine = ConvertTo-CtArgLine $argv
    $exe = [string](Get-CtProp $ctx.Config 'claude_exe' '')
    if ($DryRun) {
        Write-Output "CLAUDE ORCH RUN DRYRUN | needs_eval=$needs | evaluator=$evalId | resume=$resume"
        Write-Output "  cwd: $Ops"
        Write-Output "  cmd: `"$exe`" $argLine < `"$promptFile`""
        Write-ProcLine @()
        return
    }

    $env:AGENTOPS_ORCH_SELF_ID = $evalId   # inherited by the evaluator and the ticks it runs
    $timeoutMin = [double](Get-CtProp $e 'timeout_minutes' 40)
    Write-RunLog "evaluator start id=$evalId needs_eval=$needs timeout=${timeoutMin}m"
    # in flight: the reuse state is removed now and written back only after a successful turn, so a run killed
    # from outside (logoff, task limit) leaves nothing that would resume an interrupted session
    if ($ReuseEvaluator) { Remove-Item -LiteralPath $sessFile -Force -ErrorAction SilentlyContinue }
    $proc = Start-JobbedChild $exe $argLine $Ops $promptFile $outFile $errFile
    $stopped = ''
    if (-not $proc.WaitForExit([int]($timeoutMin * 60 * 1000))) {
        # Rule K: the evaluator never outlives its run
        $stopped = Stop-RunChild $proc "claude.exe evaluator pid $($proc.Id) (timeout ${timeoutMin}m)"
        Write-RunLog "evaluator TIMEOUT id=$evalId pid=$($proc.Id) -> taskkill /T /F -> $stopped"
        $script:RunExit = 1
    }
    $res = $null
    try { $res = Read-CtJson $outFile } catch { $res = $null }
    $subtype = [string](Get-CtProp $res 'subtype' '')
    $isErr   = [string](Get-CtProp $res 'is_error' '')
    $cost    = [string](Get-CtProp $res 'total_cost_usd' '')
    $denials = @(Get-CtProp $res 'permission_denials' @()).Count
    $text    = [string](Get-CtProp $res 'result' '')
    if ($text.Length -gt 3000) { $text = $text.Substring(0, 3000) + ' ...' }
    $exitTxt = if ($stopped) { 'killed' } else { [string]$proc.ExitCode }
    Write-RunLog "evaluator end id=$evalId exit=$exitTxt subtype=$subtype is_error=$isErr denials=$denials cost_usd=$cost`r`n    $($text -replace "`r?`n", "`r`n    ")"
    if ($subtype -ne 'success' -or $isErr -eq 'True') { $script:RunExit = 1 }
    $reuseTxt = ''
    if ($ReuseEvaluator) {
        if ($stopped -or $subtype -ne 'success' -or $isErr -eq 'True') {
            # never resume a failed / killed evaluator turn: the next run starts fresh
            Remove-Item -LiteralPath $sessFile -Force -ErrorAction SilentlyContinue
            $reuseTxt = ' | reuse=dropped (run failed)'
        } elseif ([string](Get-CtProp $res 'session_id' $evalId) -cne $evalId) {
            # the CLI answered under another session id (a fork): resuming $evalId later would skip this turn
            $reuseTxt = " | reuse=dropped (session id changed to $([string](Get-CtProp $res 'session_id' '')))"
        } else {
            $ctxTok = Get-CtTranscriptContext (Get-ClaudeTranscriptPath $ctx $evalId $Ops)
            $runsNow = $prevRuns + 1
            Write-CtText $sessFile ((([ordered]@{ schema = 'agentops-claude-eval-session/1'; session_id = $evalId; runs = $runsNow
                last_context_tokens = $ctxTok; max_turns = $MaxTurns; max_context_tokens = $MaxContextTokens; instructions_sha256 = $instrSha
                updated = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') }) | ConvertTo-Json) + "`r`n")
            $reuseTxt = " | reuse=$(if ($resume) { 'resumed' } else { 'new' }) runs=$runsNow/$MaxTurns context=$ctxTok/$MaxContextTokens"
        }
        Write-RunLog "evaluator reuse id=$evalId$reuseTxt"
    }
    Write-Output "CLAUDE ORCH RUN OK | needs_eval=$needs | evaluator=$evalId | exit=$exitTxt | subtype=$subtype | is_error=$isErr | denials=$denials | cost_usd=$cost$reuseTxt"
    Write-Output "  result: $outFile"
    Write-ProcLine @($stopped)
}

# One run per ledger (sandboxes and the live mirror never block each other)
$runKey = [System.BitConverter]::ToString(([System.Security.Cryptography.SHA256]::Create()).ComputeHash(
    [System.Text.Encoding]::UTF8.GetBytes((ConvertTo-CtFullPath $StatePath).ToLowerInvariant()))).Replace('-', '').Substring(0, 16)
$mutex = New-Object System.Threading.Mutex($false, "Local\AgentOpsClaudeOrchRun-$runKey")
$owned = $false
try { $owned = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
if (-not $owned) {
    Write-RunLog 'SKIP: a previous run is still active'
    Write-Output 'CLAUDE ORCH RUN SKIP | a previous run is still active'
    Write-Output 'PROCESSES: 0 stopped (none) | 0 left running (0)'
    $mutex.Dispose()
    exit 0
}
try {
    Invoke-ClaudeOrchRun
}
catch {
    Write-RunLog ("ERROR: " + $_.Exception.Message)
    Write-Output ("CLAUDE ORCH RUN FAIL | " + $_.Exception.Message)
    Write-ProcLine @()
    $script:RunExit = 1
}
finally {
    $mutex.ReleaseMutex()
    $mutex.Dispose()
}
exit $script:RunExit
