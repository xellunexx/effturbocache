param(
    [Parameter(Mandatory)][string]$Lane,
    [Parameter(Mandatory)][string]$Work,
    [Parameter(Mandatory)][string]$Command,
    [Parameter(Mandatory)][string]$OutName,
    [string[]]$Owned = @(),
    [string[]]$AllowedGenerated = @(),
    [string]$Ops = 'C:\Users\ochak\agentops',
    [string]$NodeDir = '',
    [switch]$NoIsolateHome,
    [string]$ExitTag = '',
    [int]$HeartbeatIntervalSec = 240,
    [switch]$Fresh               # force a real run even when the project record already has this result
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_lane-common.ps1')

# ---------------------------------------------------------------------------------------------
# Project test record (2026-12-07, Xel): every lane on one project shares ONE test battery.
# v2 (2026-12-13, Xel: "agents ... do not run the same endless pointless tests"): the key is the
# CONTENT of the work tree (git tree sha, see Get-ContentTree), not the commit, and dirty-tree runs
# are recorded too. A lane's closing run on its uncommitted work is therefore found again when
# Jarvis commits that work and the next lane tests the new BASE. Same command + same node dir +
# same files = same result; any changed byte = a real run. -Fresh or any git error -> real run.
# Records written by the v1 key (<commit>-<cmdhash>) are still reused on that clean commit.
# ---------------------------------------------------------------------------------------------
function Get-ProjectRunKey {
    param([string]$WorkDir, [string]$Cmd, [string]$Node, [string]$OpsDir, [string[]]$Exclude = @(), [string]$TempRoot = '')
    $ct = Get-ContentTree -WorkDir $WorkDir -Exclude $Exclude -TempRoot $TempRoot -OpsDir $OpsDir
    if (-not $ct) { return $null }
    $hash = Get-RecordCmdHash -Cmd $Cmd -Node $Node
    $dir = Join-Path $OpsDir "baselines\$($ct.Project)"
    $legacyFile = $null; $legacyMeta = $null
    if ($ct.Clean) {
        $legacyFile = Join-Path $dir "$($ct.Head)-$hash.txt"
        $legacyMeta = Join-Path $dir "$($ct.Head)-$hash.json"
    }
    return [pscustomobject]@{
        Project = $ct.Project; Sha = $ct.Head; Tree = $ct.Tree; Clean = $ct.Clean; CmdHash = $hash; Command = $Cmd; Dir = $dir
        File = (Join-Path $dir "t-$($ct.Tree)-$hash.txt"); Meta = (Join-Path $dir "t-$($ct.Tree)-$hash.json")
        LegacyFile = $legacyFile; LegacyMeta = $legacyMeta
    }
}

$laneDir = Join-Path $Ops "lanes\$Lane"
$outDir  = Join-Path $laneDir 'out'
if (-not (Test-Path -LiteralPath $outDir)) { [void](New-Item -ItemType Directory -Force -Path $outDir) }

# Guard against foreign changes before running tests
[void](Assert-NoCollision -LaneDir $laneDir -LaneId $Lane -WorkDir $Work -Owned $Owned -AllowedGenerated $AllowedGenerated)

$tag = if ($ExitTag) { $ExitTag } else { "${OutName}_exit" }
$outFile = Join-Path $outDir "$OutName.txt"
$useNode = [bool]($NodeDir -and $NodeDir -ne 'none')

# v5 (2026-12-07): exit 5 = BLOCKED by the environment gate; the out file carries the reason and <tag>=5.
function Stop-Blocked {
    param([string]$Reason, [string]$Detail, [string]$Body = '')
    Write-ProgressLine -LaneDir $laneDir -LaneId $Lane -Message "ERROR item -: BLOCKED: $Reason"
    Write-Output "BLOCKED: $Reason | $Detail"
    $txt = ''
    if ($Body) { $txt = "$Body`r`n" }
    $txt += "[lane-test] BLOCKED: $Reason | $Detail`r`n$tag=5`r`n"
    Write-CappedOutput -OutFile $outFile -Content $txt -ExitCode 5
    exit 5
}

# Child env: HOME/USERPROFILE isolation, NodeDir PATH prepend, PSModuleAnalysisCachePath (v5: always set here)
$laneEnv = New-LaneEnvMap -OutDir $outDir -NodeDir $NodeDir -NoIsolateHome:$NoIsolateHome
$envMap = $laneEnv.Env
$notes = New-Object 'System.Collections.Generic.List[string]'
foreach ($n in $laneEnv.Notes) { $notes.Add($n) }

# v5 lane = <LANE>\STAGE.json exists: shim and runtime drift are refused. v4 lane (no STAGE.json, Q4=A): WARN only.
$stage = Get-LaneStage -LaneDir $laneDir
$pin = ''
if ($stage.Exists) {
    if (-not $stage.Data) { Stop-Blocked -Reason 'STAGE.json unreadable' -Detail "$($stage.Path): $($stage.Error)" }
    $pin = Get-StagePin $stage.Data
}
$measuredNode = ''
if ($useNode) {
    $shim = Get-NodeShimReason -NodeDir $NodeDir -Ops $Ops
    if ($shim) {
        if ($stage.Exists) { Stop-Blocked -Reason 'node shim' -Detail "-NodeDir $NodeDir $shim; use the install folder from STAGE.json runtime.nodeDir" }
        $notes.Add("[lane-test] WARN: -NodeDir $NodeDir $shim; its version can drift (v4 lane, not refused)")
    }
    $measuredNode = Get-ChildNodeVersion -WorkDir $Work -EnvOverrides $envMap
    if ($stage.Exists) {
        if (-not $pin) {
            $notes.Add('[lane-test] WARN: STAGE.json has no runtime.pin; runtime drift not checked')
        } elseif ($measuredNode -ne $pin) {
            Stop-Blocked -Reason 'runtime drift' -Detail "child node '$measuredNode' (measured via cmd.exe with the lane env in $Work) != STAGE runtime.pin '$pin'"
        }
    }
}

# Project record reuse. Key stays command + NodeDir (existing records keep matching); the measured child node
# version is stored in the meta and, when both sides have it, must match for a reuse.
$treeTemp = Join-Path $outDir 'treekey'
$runKey = Get-ProjectRunKey -WorkDir $Work -Cmd $Command -Node $NodeDir -OpsDir $Ops -Exclude $AllowedGenerated -TempRoot $treeTemp
$recFile = $null; $recMeta = $null
if ($runKey) {
    if ((Test-Path -LiteralPath $runKey.File) -and (Test-Path -LiteralPath $runKey.Meta)) {
        $recFile = $runKey.File; $recMeta = $runKey.Meta
    } elseif ($runKey.LegacyFile -and (Test-Path -LiteralPath $runKey.LegacyFile) -and (Test-Path -LiteralPath $runKey.LegacyMeta)) {
        $recFile = $runKey.LegacyFile; $recMeta = $runKey.LegacyMeta
    }
}
if (-not $Fresh -and $recFile) {
    $meta = [IO.File]::ReadAllText($recMeta) | ConvertFrom-Json
    $recNode = [string](Get-JsonProp $meta 'nodeVersion')
    if ($useNode -and $recNode -and $measuredNode -and ($recNode -ne $measuredNode)) {
        $notes.Add("[lane-test] project record NOT reused: recorded child node $recNode != measured $measuredNode; real run")
    } else {
        $prev = [IO.File]::ReadAllText($recFile)
        $nodeNote = ''
        if ($useNode) {
            $rn = if ($recNode) { $recNode } else { 'not recorded' }
            $nodeNote = " Child node at record time: $rn; measured now: $measuredNode."
        }
        $nowState = if ($runKey.Clean) { "clean tree at commit $($runKey.Sha)" } else { "uncommitted edits on commit $($runKey.Sha)" }
        $recTree = [string](Get-JsonProp $meta 'tree')
        $recState = [string](Get-JsonProp $meta 'state')
        $recWhere = if ($recState -eq 'dirty') { "uncommitted edits on commit $($meta.commit)" } else { "clean tree at commit $($meta.commit)" }
        $sameFiles = if ($recTree) { "same files (content tree $($runKey.Tree.Substring(0,12)))" } else { 'same commit, clean tree' }
        $note = "[lane-test] REUSED from the project test record: project $($runKey.Project), $sameFiles, same command. " +
                "Now: $nowState. Recorded: lane $($meta.lane) at $($meta.when) on $recWhere, exit $($meta.exit).$nodeNote Not rerun (saves the wait). Use -Fresh only if you must force a real run."
        $prefixR = if ($notes.Count -gt 0) { ($notes -join "`r`n") + "`r`n" } else { '' }
        $finalText = "$prefixR$note`r`n$prev`r`n$tag=$($meta.exit)`r`n"
        Write-CappedOutput -OutFile $outFile -Content $finalText -ExitCode ([int]$meta.exit)
        exit ([int]$meta.exit)
    }
}

$cmdArgs = Get-LaneCmdArguments -Command $Command -NodeDir $NodeDir
$lockPattern = 'EADDRINUSE|EBUSY|ELOCKED|lock error'
$res = Invoke-HiddenProcess -FilePath 'cmd.exe' -Arguments $cmdArgs -WorkingDirectory $Work -EnvOverrides $envMap `
    -HeartbeatLaneDir $laneDir -HeartbeatLaneId $Lane -HeartbeatLabel $OutName -HeartbeatIntervalSec $HeartbeatIntervalSec

$retried = $false
if ($res.ExitCode -ne 0 -and $res.Output -match $lockPattern) {
    Start-Sleep -Seconds 1
    $res = Invoke-HiddenProcess -FilePath 'cmd.exe' -Arguments $cmdArgs -WorkingDirectory $Work -EnvOverrides $envMap `
        -HeartbeatLaneDir $laneDir -HeartbeatLaneId $Lane -HeartbeatLabel "$OutName-retry" -HeartbeatIntervalSec $HeartbeatIntervalSec
    $notes.Add('[lane-test] retried once after transient lock/port error')
    $retried = $true
}

$childNode = ''
if ($useNode) { $childNode = Get-NodeVersionFromOutput $res.Output }
$prefix = if ($notes.Count -gt 0) { ($notes -join "`r`n") + "`r`n" } else { '' }
if ($useNode -and $stage.Exists -and $pin -and ($childNode -ne $pin)) {
    # The pre-probe matched but the run itself used another node: the result does not count.
    Stop-Blocked -Reason 'runtime drift' -Detail "the run printed child node '$childNode' != STAGE runtime.pin '$pin'; result discarded (real exit $($res.ExitCode))" -Body "$prefix$($res.Output)"
}
$finalText = "$prefix$($res.Output)`r`n$tag=$($res.ExitCode)`r`n"
Write-CappedOutput -OutFile $outFile -Content $finalText -ExitCode $res.ExitCode

# Publish every real run to the project record, clean or dirty (never env failures, never a retried run,
# never if the files changed while it ran: the content key before and after must be the same).
# index.tsv column 2 is the commit for a clean tree and the word 'worktree' for uncommitted edits, so a
# reader looking up a commit never mistakes a dirty run for that commit's result; column 7 is tree=<sha>.
$envBroken = 'ERR_MODULE_NOT_FOUND|Cannot find module|EADDRINUSE|EBUSY|ELOCKED|lock error|is not recognized as an internal'
if ($runKey -and -not $retried -and ($res.Output -notmatch $envBroken)) {
    try {
        $after = Get-ProjectRunKey -WorkDir $Work -Cmd $Command -Node $NodeDir -OpsDir $Ops -Exclude $AllowedGenerated -TempRoot $treeTemp
        if ($after -and $after.File -eq $runKey.File) {
            [void](New-Item -ItemType Directory -Force -Path $runKey.Dir)
            $recNodeVersion = if ($childNode) { $childNode } else { $null }
            $state = if ($runKey.Clean) { 'clean' } else { 'dirty' }
            $metaObj = [ordered]@{
                project = $runKey.Project; commit = $runKey.Sha; tree = $runKey.Tree; state = $state
                command = $runKey.Command; node = $NodeDir
                exit = $res.ExitCode; lane = $Lane; outName = $OutName; when = (Get-Date -Format 'yyyy-MM-dd HH:mm')
                nodeVersion = $recNodeVersion
            }
            $tmp = "$($runKey.File).tmp-$PID"
            [IO.File]::WriteAllText($tmp, "$($res.Output)", (New-Object Text.UTF8Encoding $false))
            Move-Item -LiteralPath $tmp -Destination $runKey.File -Force
            [IO.File]::WriteAllText($runKey.Meta, ($metaObj | ConvertTo-Json), (New-Object Text.UTF8Encoding $false))
            $idx = Join-Path $runKey.Dir 'index.tsv'
            $col2 = if ($runKey.Clean) { $runKey.Sha } else { 'worktree' }
            $line = "$($metaObj.when)`t$col2`t$($runKey.CmdHash)`texit=$($res.ExitCode)`t$Lane`t$($runKey.Command)`ttree=$($runKey.Tree)`r`n"
            [IO.File]::AppendAllText($idx, $line, (New-Object Text.UTF8Encoding $false))
        }
    } catch { }
}
exit $res.ExitCode
