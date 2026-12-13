param(
    [Parameter(Mandatory)][string]$Lane,
    [Parameter(Mandatory)][string]$Work,
    [string[]]$Owned = @(),
    [string[]]$AllowedGenerated = @(),
    [string[]]$FocusedCmds = @(),
    [string]$FullTestCmd = 'npm test',
    [string]$Base = 'HEAD',
    [string]$Ops = 'C:\Users\ochak\agentops',
    [string]$NodeDir = '',
    [switch]$NoIsolateHome,
    [switch]$SkipFocusedWhenFull,
    [int]$HeartbeatIntervalSec = 240
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_lane-common.ps1')

$laneDir    = Join-Path $Ops "lanes\$Lane"
$snapDir    = Join-Path $laneDir 'snapshots'
if (-not (Test-Path $snapDir)) { [void](New-Item -ItemType Directory -Path $snapDir -Force) }
$testScript = Join-Path $PSScriptRoot 'lane-test.ps1'

Write-ProgressLine -LaneDir $laneDir -LaneId $Lane -Message 'START item verify: focused suites + full test + final patch'

$commonArgs = @{
    Lane                 = $Lane
    Work                 = $Work
    Owned                = $Owned
    AllowedGenerated     = $AllowedGenerated
    Ops                  = $Ops
    NodeDir              = $NodeDir
    HeartbeatIntervalSec = $HeartbeatIntervalSec
}
if ($NoIsolateHome) { $commonArgs['NoIsolateHome'] = $true }

# v5: -FocusedCmds accepts an array, a ';;'-delimited string, or a ';'-delimited string (';;' wins when present).
# Rule J8: when -SkipFocusedWhenFull is set and -FullTestCmd is present, skip redundant focused re-runs (full suite covers them).
$split = Split-CommandList -Items $FocusedCmds
$focusedList = @($split.Items)
if ($SkipFocusedWhenFull -and $FullTestCmd) {
    Write-Output "[lane-verify] Rule J8: skipping $($focusedList.Count) focused command(s) because FullTestCmd covers the full suite"
    $focusedList = @()
} else {
    Write-Output "[lane-verify] focused commands: $($focusedList.Count) (split mode: $($split.Mode))"
    $k = 1
    foreach ($c in $focusedList) { Write-Output "  focused-${k}: $c"; $k++ }
}
$idx = 1
foreach ($cmd in $focusedList) {
    $name = "focused-$idx"
    & $testScript @commonArgs -Command $cmd -OutName $name
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    $idx++
}

# Tier 2 Full test suite ONCE, hidden, forcing TURBO_NO_CACHE=1 (Rule J8: zero cache skips at Closing), always appending npm_test_exit=<code>
$prevTurboNoCache = $env:TURBO_NO_CACHE
$env:TURBO_NO_CACHE = '1'
try {
    & $testScript @commonArgs -Command $FullTestCmd -OutName 'npm-full' -ExitTag 'npm_test_exit'
    $fullExit = $LASTEXITCODE
} finally {
    if ($null -eq $prevTurboNoCache) { Remove-Item Env:TURBO_NO_CACHE -ErrorAction SilentlyContinue }
    else { $env:TURBO_NO_CACHE = $prevTurboNoCache }
}

# Rule C final snapshot: stage owned files only + write snapshots\item-final.patch via --output
# v5: an empty / whole-tree owned list is never staged (it would act like 'git add -A'); tests above still ran.
$ownedRefusal = Get-OwnedRefusal -Owned $Owned
$patchLabel = 'snapshots\item-final.patch'
if ($ownedRefusal) {
    Write-Output "WARN: $ownedRefusal -> nothing staged, item-final.patch not written"
    $patchLabel = 'none'
    $pFinalBytes = 0
} else {
    [void](Invoke-StageOwnedFiles -WorkDir $Work -Owned $Owned -LaneDir $laneDir)
    $baseRef = if ($Base -and $Base -ne 'none') { $Base } else { 'HEAD' }
    $pFinal = Join-Path $snapDir 'item-final.patch'
    $diffRes = Invoke-HiddenProcess -FilePath 'git' -Arguments "diff --cached --binary --no-ext-diff --output=`"$pFinal`" $baseRef" -WorkingDirectory $Work
    if ($diffRes.ExitCode -ne 0) {
        throw "git diff for item-final.patch failed (exit $($diffRes.ExitCode)): $($diffRes.Output)"
    }
    $pFinalBytes = if (Test-Path $pFinal) { (Get-Item $pFinal).Length } else { 0 }
}

# Final collision check
$nowLines = @(Assert-NoCollision -LaneDir $laneDir -LaneId $Lane -WorkDir $Work -Owned $Owned -AllowedGenerated $AllowedGenerated)

# Rule K process sweep: shut down any lingering delivery processes tied to <WORK>/<LANE>
$procsScript = Join-Path $PSScriptRoot 'lane-procs.ps1'
if (Test-Path -LiteralPath $procsScript) {
    & $procsScript -Mode Sweep -Lane $Lane -Work $Work -Ops $Ops
    if ($LASTEXITCODE -ne 0 -and $fullExit -eq 0) { $fullExit = $LASTEXITCODE }
}

Write-ProgressLine -LaneDir $laneDir -LaneId $Lane -Message "DONE item verify: npm_test_exit=$fullExit"
Write-Output "VERIFY SUMMARY | npm_test_exit=$fullExit | final_patch=$patchLabel (${pFinalBytes}B) | dirty_files=$($nowLines.Count)"
exit $fullExit
