param(
    [string]$Ops       = 'C:\Users\ochak\agentops',
    [string]$Config    = '',
    [string]$StatePath = '',
    [string]$StatusOut = '',
    [switch]$TickOnly,
    [switch]$DryRun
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
    $p = @{ FilePath = $Exe; ArgumentList = $ArgLine; WorkingDirectory = $Cwd; RedirectStandardOutput = $Out; RedirectStandardError = $Err; WindowStyle = 'Hidden'; PassThru = $true }
    if ($In) { $p['RedirectStandardInput'] = $In }
    $proc = Start-Process @p
    $null = $proc.Handle   # PS 5.1: keeps ExitCode readable after exit
    try { $null = New-CtKillOnCloseJob $proc } catch { Write-RunLog ("WARN kill-on-close job failed for pid $($proc.Id): " + $_.Exception.Message) }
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
    $evalId = [guid]::NewGuid().ToString()
    $promptFile = Join-Path $runDir "$evalId.prompt.md"
    $outFile    = Join-Path $runDir "$evalId.result.json"
    $errFile    = Join-Path $runDir "$evalId.stderr.txt"
    $fence = '```'
    $promptBody = (Read-CtText $promptSrc) + "`r`n`r`n## Tick output (this run, $(Get-Date -Format 'yyyy-MM-dd HH:mm') Europe/Sofia)`r`n`r`n$fence`r`n" + ($tickOut -join "`r`n") + "`r`n$fence`r`n"
    Write-CtText $promptFile $promptBody

    $argv = Get-ClaudeEvaluatorArgv $ctx $evalId
    $argLine = ConvertTo-CtArgLine $argv
    $exe = [string](Get-CtProp $ctx.Config 'claude_exe' '')
    if ($DryRun) {
        Write-Output "CLAUDE ORCH RUN DRYRUN | needs_eval=$needs | evaluator=$evalId"
        Write-Output "  cwd: $Ops"
        Write-Output "  cmd: `"$exe`" $argLine < `"$promptFile`""
        Write-ProcLine @()
        return
    }

    $env:AGENTOPS_ORCH_SELF_ID = $evalId   # inherited by the evaluator and the ticks it runs
    $timeoutMin = [double](Get-CtProp $e 'timeout_minutes' 40)
    Write-RunLog "evaluator start id=$evalId needs_eval=$needs timeout=${timeoutMin}m"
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
    Write-Output "CLAUDE ORCH RUN OK | needs_eval=$needs | evaluator=$evalId | exit=$exitTxt | subtype=$subtype | is_error=$isErr | denials=$denials | cost_usd=$cost"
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
    $script:RunExit = 1
}
finally {
    $mutex.ReleaseMutex()
    $mutex.Dispose()
}
exit $script:RunExit
