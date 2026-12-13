param(
    [switch]$Install,
    [switch]$Uninstall,
    [switch]$Status,
    [switch]$Plan,
    [switch]$ReuseEvaluator,
    [ValidateRange(1, 60)][int]$IntervalMinutes = 3,
    [string]$TaskName = 'AgentOps Claude Orchestrator',
    [string]$Ops = 'C:\Users\ochak\agentops'
)
# claude-orch-schedule.ps1 - Windows Task Scheduler wiring for the AgentOps v5 Claude mirror orchestrator
# (Claude counterpart of the Antigravity sidecar "CRON_TZ=Europe/Sofia */3 * * * *", Rig v2.2: 3 minutes keeps
# consecutive evaluator calls inside the 5-minute prompt-cache TTL; ticks with nothing to evaluate cost 0 tokens).
#   -Install    register/replace the task: every -IntervalMinutes (default 3), current user, only while logged on,
#               no elevation, MultipleInstances=IgnoreNew, execution limit = tick + evaluator timeouts
#               (claude-mirror.json) + 5 min. Runs claude-orch-run.ps1
#               through `conhost.exe --headless` so no console window flashes (conhost reports exit 0; the
#               real outcome is in orchestrator\claude-orch-runs\<date>.log).
#   -ReuseEvaluator  (with -Install / -Plan) the task passes -ReuseEvaluator to claude-orch-run.ps1: opt-in warm
#               evaluator session, rotated at 160k context tokens / 20 runs. Off unless given (opt-in flag only).
#   -Plan       print what -Install would register (interval, action, time limit) and change nothing.
#   -Uninstall  remove the task.
#   -Status     show state, last/next run and last result.
# A persistent OS setting: install only with Xel's explicit approval (D1=A approved 2026-12-13).
# Windows PowerShell 5.1 & pwsh 7 compatible. ASCII only.

$ErrorActionPreference = 'Stop'
$run = Join-Path $PSScriptRoot 'claude-orch-run.ps1'

function Show-TaskStatus {
    $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($null -eq $t) { Write-Output "SCHEDULE STATUS | task='$TaskName' | installed=no"; return }
    $i = Get-ScheduledTaskInfo -TaskName $TaskName
    $rep = ''
    if ($t.Triggers.Count -gt 0 -and $t.Triggers[0].Repetition) { $rep = [string]$t.Triggers[0].Repetition.Interval }
    Write-Output ("SCHEDULE STATUS | task='{0}' | installed=yes | state={1} | every={2} | last_run={3} | last_result={4} | next_run={5}" -f `
        $TaskName, $t.State, $rep, $i.LastRunTime, $i.LastTaskResult, $i.NextRunTime)
    Write-Output ("  action: {0} {1}" -f $t.Actions[0].Execute, $t.Actions[0].Arguments)
}

if ($Install -or $Plan) {
    if (-not (Test-Path -LiteralPath $run -PathType Leaf)) { throw "claude-orch-run.ps1 not found next to this script: $run" }
    $ps51 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
    $psArgs = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$run`" -Ops `"$Ops`""
    if ($ReuseEvaluator) { $psArgs += ' -ReuseEvaluator' }   # opt-in only: never added unless asked for
    $actionArgs = "--headless `"$ps51`" $psArgs"
    # Time limit derived from the config, never a second hard-coded number: tick + evaluator timeouts + 5 min
    # slack, so the run's own timeout (which kills and logs) always fires before Task Scheduler's (which kills
    # run.ps1; its kill-on-close job then takes the children down with it). Overlapping intervals are safe:
    # MultipleInstances=IgnoreNew plus the run's own ledger mutex skip a tick while a long evaluation runs.
    $cfgPath = Join-Path $Ops 'orchestrator\claude-mirror.json'
    $cfgObj = Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $evalMin = 40; $tickMin = 5
    if ($cfgObj.PSObject.Properties['tick_timeout_minutes']) { $tickMin = [double]$cfgObj.tick_timeout_minutes }
    if ($cfgObj.evaluator -and $cfgObj.evaluator.PSObject.Properties['timeout_minutes']) { $evalMin = [double]$cfgObj.evaluator.timeout_minutes }
    $limitMin = [int][Math]::Ceiling($tickMin + $evalMin + 5)
    if ($Plan) {
        Write-Output "SCHEDULE PLAN | task='$TaskName' | every=${IntervalMinutes}m | time_limit=${limitMin}m | reuse_evaluator=$([bool]$ReuseEvaluator) | nothing registered"
        Write-Output "  action: $conhost $actionArgs"
        exit 0
    }
    $action = New-ScheduledTaskAction -Execute $conhost -Argument $actionArgs -WorkingDirectory $Ops
    $trigger = New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(1)) -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes)
    $settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes $limitMin) `
        -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    $userId = if ($env:USERDOMAIN) { "$env:USERDOMAIN\$env:USERNAME" } else { $env:USERNAME }
    $principal = New-ScheduledTaskPrincipal -UserId $userId -LogonType Interactive -RunLevel Limited
    $reuseTxt = if ($ReuseEvaluator) { ' Warm evaluator session reused, rotated at 160k context tokens / 20 runs.' } else { '' }
    $desc = "AgentOps v5 Claude Code mirror orchestrator (Rig v2.2): every $IntervalMinutes minutes tracks Claude mirror sessions, evaluates finished turns on Sonnet, and closes / pauses / launches the next v5.1-gated turn.$reuseTxt Ledger: orchestrator\claude-state.json. Remove: claude-orch-schedule.ps1 -Uninstall"
    $null = Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Description $desc -Force
    Write-Output "SCHEDULE INSTALLED | task='$TaskName' | every=${IntervalMinutes}m | time_limit=${limitMin}m | first run ~1 min"
    Show-TaskStatus
    exit 0
}
if ($Uninstall) {
    $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($null -eq $t) { Write-Output "SCHEDULE UNINSTALL NOOP | task='$TaskName' not installed"; exit 0 }
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Output "SCHEDULE UNINSTALLED | task='$TaskName'"
    exit 0
}
Show-TaskStatus
exit 0
