param([Parameter(Mandatory = $true)][string]$Spec)
# claude-worker-host.ps1 - hidden host for ONE Claude Code worker turn (AgentOps v5 Claude mirror).
# Started by New-ClaudeSession (_claude-transport.ps1) through Win32_Process.Create, so it lives outside the
# process tree of the tick/evaluator that launched it. It:
#   1. writes host.json (its own PID + start ticks) first, so the session is identifiable even if the launcher
#      died before recording the host PID;
#   2. runs `claude -p` with stdin/stdout/stderr redirected to the session folder;
#   3. puts the worker in a kill-on-close job: if this host dies for any reason, the OS kills the worker and every
#      descendant it started (no orphans, Rule K); when the turn ends normally, leftovers in the job die with it;
#   4. writes worker.json (worker PID + start ticks), waits, then writes exit.txt (atomic).
# `claude-orch-tick.ps1 -StopSession <id>` kills this host's tree by recorded identity.
# Windows PowerShell 5.1 and pwsh 7 compatible. ASCII only.

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_claude-transport.ps1')

$s = Read-CtJson $Spec
if ($null -eq $s) { exit 255 }
$exitFile = [string]$s.exit_file
$sessDir = Split-Path -Parent $exitFile
try {
    Write-CtJson (Join-Path $sessDir 'host.json') ([ordered]@{ pid = $PID; start_ticks = (Get-CtStartTicks $PID) })
    $envMap = Get-CtProp $s 'env' $null
    if ($null -ne $envMap) {
        foreach ($p in $envMap.PSObject.Properties) {
            [Environment]::SetEnvironmentVariable($p.Name, [string]$p.Value, 'Process')
        }
    }
    $argLine = ConvertTo-CtArgLine @($s.args)
    Initialize-CtJobType   # pre-compile C# Job helper BEFORE Start-Process (eliminates cold Add-Type race)
    $proc = Start-Process -FilePath ([string]$s.exe) -ArgumentList $argLine -WorkingDirectory ([string]$s.cwd) `
        -RedirectStandardInput ([string]$s.stdin) -RedirectStandardOutput ([string]$s.stdout) `
        -RedirectStandardError ([string]$s.stderr) -NoNewWindow -PassThru
    $null = $proc.Handle   # PS 5.1: holding the handle keeps ExitCode readable after exit (measured: empty without it)
    $jobNote = 'job=kill-on-close'
    try {
        $null = New-CtKillOnCloseJob $proc
    } catch {
        $jobErr = $_.Exception.Message
        if ($proc.HasExited -and $env:AGENTOPS_FAULT_JOB_FAIL -ne '1') {
            $jobNote = 'job=fast-exit'
        } else {
            $killOk = $false
            for ($a = 0; $a -lt 2; $a++) {
                if ($proc.HasExited) { $killOk = $true; break }
                $null = Invoke-CtTaskkill $proc.Id
                if ($proc.WaitForExit(5000)) { $killOk = $true; break }
            }
            $killState = if ($killOk -or $proc.HasExited) { 'child_killed=true' } else { 'child_killed=FALSE_STILL_ALIVE' }
            throw "fail-closed: kill-on-close job failed ($jobErr); $killState; launch aborted"
        }
    }
    Write-CtJson (Join-Path $sessDir 'worker.json') ([ordered]@{ pid = $proc.Id; start_ticks = (Get-CtStartTicks $proc.Id); note = $jobNote })
    $timeoutMin = [double](Get-CtProp $s 'timeout_minutes' 0)
    if ($timeoutMin -gt 0) {
        if (-not $proc.WaitForExit([int]([math]::Max(1, $timeoutMin * 60 * 1000)))) {
            $null = Invoke-CtTaskkill $proc.Id
            $null = $proc.WaitForExit(5000)
            Write-CtText $exitFile ("exit=124`r`nhost_error=worker timeout (${timeoutMin}m)`r`n")
            exit 124
        }
    } else {
        $proc.WaitForExit()
    }
    Write-CtText $exitFile ("exit=" + $proc.ExitCode + "`r`n")
    exit 0
} catch {
    Write-CtText $exitFile ("exit=255`r`nhost_error=" + $_.Exception.Message + "`r`n")
    exit 255
}
