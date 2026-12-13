<#
lane-run.ps1 - detached, hidden runner for long lane commands (BRIEF v5, proposal 4.4; contract: briefs\V5-ROLLOUT-SPEC.md).

Parent mode:
  lane-run.ps1 -Lane <id> -Work <dir> -Command "<cmd line for cmd.exe>" -Tag <name>
               [-NodeDir <dir>] [-NoIsolateHome] [-Env "K=V;;K2=V2"] [-Ops <dir>] [-HeartbeatIntervalSec 240]
  Writes <LANE>\out\<Tag>.run.json, starts "powershell.exe -File lane-run.ps1 -Spec <json>" through
  Win32_Process.Create (CIM, Win32_ProcessStartup ShowWindow=0). The child is created by the WMI provider host,
  so it is NOT in the caller's process tree and survives a tree kill of the caller. Registers the child pid in
  <LANE>\out\pids.txt (pid<TAB>startTimeUtcTicks<TAB>tag<TAB>yyyy-MM-dd HH:mm) and returns at once.
  Exit: 0 started | 2 bad arguments / tag already running | 5 BLOCKED (node shim, v5 lane) | 6 start failed.

Child mode (-Spec <json>):
  Applies env (PATH prepend NodeDir, HOME/USERPROFILE -> <LANE>\out\home unless NoIsolateHome,
  PSModuleAnalysisCachePath, extra env last), runs "cmd.exe /d /c <Command>" in Work, streams stdout+stderr
  line by line to <LANE>\out\<Tag>.out.txt, and finally writes <LANE>\out\<Tag>.exit = "<Tag>_exit=<code>"
  via temp file + rename. Runner failure: code 255. v5 lane runtime drift: code 5, command not run.
  Note: a Win32_Process.Create child starts from the user's default environment (registry), not the caller's;
  pass anything else with -Env.
#>
param(
    [string]$Lane = '',
    [string]$Work = '',
    [string]$Command = '',
    [string]$Tag = '',
    [string]$NodeDir = '',
    [switch]$NoIsolateHome,
    [string]$Env = '',
    [string]$Ops = 'C:\Users\ochak\agentops',
    [int]$HeartbeatIntervalSec = 240,
    [string]$Spec = ''
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_lane-common.ps1')

function Write-AtomicText {
    param([string]$Path, [string]$Text)
    $tmp = "$Path.tmp-$PID"
    [IO.File]::WriteAllText($tmp, $Text, $script:Utf8NoBom)
    # The rename is the publish step: a reader sees no file or the whole line, never half of it.
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
    [IO.File]::Move($tmp, $Path)
}

function ConvertFrom-EnvString {
    param([string]$Text)
    $h = [ordered]@{}
    if (-not $Text) { return $h }
    foreach ($pair in ($Text -split ';;')) {
        $t = $pair.Trim()
        if (-not $t) { continue }
        $eq = $t.IndexOf('=')
        if ($eq -lt 1) { throw "bad -Env entry '$t' (expected K=V, entries separated by ';;')" }
        $h[$t.Substring(0, $eq).Trim()] = $t.Substring($eq + 1)
    }
    return $h
}

function Get-ProcessStartTicks {
    param([int]$ProcessId)
    try { return (Get-Process -Id $ProcessId -ErrorAction Stop).StartTime.ToUniversalTime().Ticks } catch { return [long]0 }
}

# =============================================================================================
# CHILD MODE
# =============================================================================================
if ($Spec) {
    $s = [IO.File]::ReadAllText($Spec) | ConvertFrom-Json
    $sTag = [string]$s.tag
    $outFile = [string]$s.out
    $exitFile = [string]$s.exitFile
    $laneDir = [string]$s.laneDir
    $sLane = [string]$s.lane
    $code = 255
    $fs = $null
    $sw = $null
    try {
        $fs = New-Object IO.FileStream($outFile, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite)
        $sw = New-Object IO.StreamWriter($fs, $script:Utf8NoBom)
        $sw.AutoFlush = $true
        $sw.WriteLine("[lane-run] tag=$sTag | runner pid=$PID | cwd=$($s.work) | started $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
        foreach ($n in @($s.notes)) { if ($n) { $sw.WriteLine([string]$n) } }

        $sNode = [string]$s.nodeDir
        $useNode = [bool]($sNode -and $sNode -ne 'none')
        $laneEnv = New-LaneEnvMap -OutDir (Join-Path $laneDir 'out') -NodeDir $sNode -NoIsolateHome:([bool]$s.noIsolateHome)
        $envMap = $laneEnv.Env
        foreach ($n in $laneEnv.Notes) { $sw.WriteLine(($n -replace '^\[lane-test\]', '[lane-run]')) }
        $extra = Get-JsonProp $s 'env'
        if ($extra) { foreach ($pr in $extra.PSObject.Properties) { $envMap[$pr.Name] = [string]$pr.Value } }

        $blocked = ''
        if ($useNode) {
            $pin = [string]$s.pin
            if ($pin) {
                $measured = Get-ChildNodeVersion -WorkDir ([string]$s.work) -EnvOverrides $envMap
                if ($measured -ne $pin) { $blocked = "runtime drift: child node '$measured' != STAGE runtime.pin '$pin'" }
            }
        }

        if ($blocked) {
            $sw.WriteLine("[lane-run] BLOCKED: $blocked (command not run)")
            Write-ProgressLine -LaneDir $laneDir -LaneId $sLane -Message "ERROR item -: BLOCKED: $blocked (lane-run $sTag)"
            $code = 5
        } else {
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = 'cmd.exe'
            $psi.Arguments = Get-LaneCmdArguments -Command ([string]$s.command) -NodeDir $sNode
            $psi.WorkingDirectory = [string]$s.work
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $psi.StandardOutputEncoding = $script:Utf8NoBom
            $psi.StandardErrorEncoding = $script:Utf8NoBom
            foreach ($k in $envMap.Keys) { $psi.EnvironmentVariables[$k] = [string]$envMap[$k] }

            $p = New-Object System.Diagnostics.Process
            $p.StartInfo = $psi
            [void]$p.Start()
            $sw.WriteLine("[lane-run] cmd.exe pid=$($p.Id)")

            $oT = $p.StandardOutput.ReadLineAsync()
            $eT = $p.StandardError.ReadLineAsync()
            $hb = [int]$s.heartbeatSec
            $clock = [Diagnostics.Stopwatch]::StartNew()
            $nextHb = $hb
            while ($null -ne $oT -or $null -ne $eT) {
                $pending = New-Object 'System.Collections.Generic.List[System.Threading.Tasks.Task]'
                if ($null -ne $oT) { $pending.Add($oT) }
                if ($null -ne $eT) { $pending.Add($eT) }
                [void][System.Threading.Tasks.Task]::WaitAny($pending.ToArray(), 1000)
                if ($null -ne $oT -and $oT.IsCompleted) {
                    $line = $oT.Result
                    if ($null -eq $line) { $oT = $null } else { $sw.WriteLine($line); $oT = $p.StandardOutput.ReadLineAsync() }
                }
                if ($null -ne $eT -and $eT.IsCompleted) {
                    $line = $eT.Result
                    if ($null -eq $line) { $eT = $null } else { $sw.WriteLine($line); $eT = $p.StandardError.ReadLineAsync() }
                }
                if ($hb -gt 0 -and $clock.Elapsed.TotalSeconds -ge $nextHb) {
                    Write-ProgressLine -LaneDir $laneDir -LaneId $sLane -Message "STILL item -: lane-run $sTag running ($([int]$clock.Elapsed.TotalSeconds)s elapsed)"
                    $nextHb += $hb
                }
            }
            $p.WaitForExit()
            $code = $p.ExitCode
        }
    } catch {
        $code = 255
        try { if ($sw) { $sw.WriteLine("[lane-run] RUNNER ERROR: $($_.Exception.Message)") } } catch { }
    } finally {
        try {
            if ($sw) { $sw.WriteLine("${sTag}_exit=$code"); $sw.Flush(); $sw.Dispose() }
            elseif ($fs) { $fs.Dispose() }
        } catch { }
        Write-AtomicText -Path $exitFile -Text "${sTag}_exit=$code`r`n"
    }
    exit $code
}

# =============================================================================================
# PARENT MODE
# =============================================================================================
function Stop-Usage { param([string]$Msg) Write-Output "RUN FAIL: $Msg"; exit 2 }

if (-not $Lane) { Stop-Usage '-Lane is required' }
if (-not $Work) { Stop-Usage '-Work is required' }
if (-not $Command) { Stop-Usage '-Command is required' }
if (-not $Tag) { Stop-Usage '-Tag is required' }
if ($Tag -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$') { Stop-Usage "-Tag '$Tag' must match [A-Za-z0-9][A-Za-z0-9._-]{0,63}" }
if (-not (Test-Path -LiteralPath $Work -PathType Container)) { Stop-Usage "-Work '$Work' is not a folder" }
$Work = Get-FullPathSafe $Work
try { $extraEnv = ConvertFrom-EnvString $Env } catch { Stop-Usage "$($_.Exception.Message)" }

$laneDir = Join-Path $Ops "lanes\$Lane"
$outDir = Join-Path $laneDir 'out'
if (-not (Test-Path -LiteralPath $outDir)) { [void](New-Item -ItemType Directory -Force -Path $outDir) }
$specFile = Join-Path $outDir "$Tag.run.json"
$outFile = Join-Path $outDir "$Tag.out.txt"
$exitFile = Join-Path $outDir "$Tag.exit"
$pidsFile = Join-Path $outDir 'pids.txt'

# Refuse a second live run with the same tag (pid + start ticks from the registry)
if (Test-Path -LiteralPath $pidsFile) {
    foreach ($l in [IO.File]::ReadAllLines($pidsFile)) {
        $f = $l -split "`t"
        if ($f.Count -lt 3 -or $f[2] -ne $Tag) { continue }
        $oldPid = 0; [void][int]::TryParse($f[0], [ref]$oldPid)
        $oldTicks = [long]0; [void][long]::TryParse($f[1], [ref]$oldTicks)
        if ($oldPid -gt 0 -and $oldTicks -gt 0 -and (Get-ProcessStartTicks $oldPid) -eq $oldTicks) {
            Stop-Usage "tag '$Tag' is already running (pid $oldPid); wait for $exitFile or pick another -Tag"
        }
    }
}

# Node gate (same rule as lane-test): v5 lane refuses the nvm shim; v4 lane gets a WARN line in the out file
$notes = New-Object 'System.Collections.Generic.List[string]'
$stage = Get-LaneStage -LaneDir $laneDir
$pin = ''
if ($stage.Exists) {
    if (-not $stage.Data) { Write-Output "BLOCKED: STAGE.json unreadable | $($stage.Path): $($stage.Error)"; exit 5 }
    $pin = Get-StagePin $stage.Data
}
if ($NodeDir -and $NodeDir -ne 'none') {
    $shim = Get-NodeShimReason -NodeDir $NodeDir -Ops $Ops
    if ($shim) {
        if ($stage.Exists) {
            Write-ProgressLine -LaneDir $laneDir -LaneId $Lane -Message "ERROR item -: BLOCKED: node shim (lane-run $Tag)"
            Write-Output "BLOCKED: node shim | -NodeDir $NodeDir $shim; use the install folder from STAGE.json runtime.nodeDir"
            exit 5
        }
        $notes.Add("[lane-run] WARN: -NodeDir $NodeDir $shim; its version can drift (v4 lane, not refused)")
    }
    if ($stage.Exists -and -not $pin) { $notes.Add('[lane-run] WARN: STAGE.json has no runtime.pin; runtime drift not checked') }
}

foreach ($old in @($exitFile, $outFile)) { if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force } }

$specObj = [ordered]@{
    schema        = 'agentops-run/1'
    lane          = $Lane
    laneDir       = $laneDir
    ops           = $Ops
    work          = $Work
    command       = $Command
    tag           = $Tag
    nodeDir       = $NodeDir
    pin           = $pin
    noIsolateHome = [bool]$NoIsolateHome
    env           = $extraEnv
    heartbeatSec  = $HeartbeatIntervalSec
    out           = $outFile
    exitFile      = $exitFile
    notes         = @($notes)
    created       = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
}
Write-AtomicText -Path $specFile -Text ($specObj | ConvertTo-Json -Depth 5)

$ps51 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$self = $PSCommandPath
if (-not $self) { $self = Join-Path $PSScriptRoot 'lane-run.ps1' }
$cmdLine = "`"$ps51`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$self`" -Spec `"$specFile`""

$startupClass = Get-CimClass -ClassName Win32_ProcessStartup
$startup = New-CimInstance -CimClass $startupClass -Property @{ ShowWindow = [uint16]0 } -ClientOnly
$r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{
    CommandLine               = $cmdLine
    CurrentDirectory          = $Work
    ProcessStartupInformation = $startup
}
$rv = [int]$r.ReturnValue
if ($rv -ne 0) {
    Write-ProgressLine -LaneDir $laneDir -LaneId $Lane -Message "ERROR item -: lane-run $Tag start failed (Win32_Process.Create ReturnValue=$rv)"
    Write-Output "RUN FAIL: Win32_Process.Create ReturnValue=$rv | spec=$specFile"
    exit 6
}
$childPid = [int]$r.ProcessId
$ticks = Get-ProcessStartTicks $childPid
[IO.File]::AppendAllText($pidsFile, "$childPid`t$ticks`t$Tag`t$(Get-Date -Format 'yyyy-MM-dd HH:mm')`r`n", $script:Utf8NoBom)
Write-Output "RUN STARTED | tag=$Tag | pid=$childPid | out=$outFile | exit-file=$exitFile"
exit 0
