param(
    [Parameter(Mandatory)][string]$Lane,
    [Parameter(Mandatory)][string]$Work,
    [Parameter(Mandatory)][int]$Item,
    [string[]]$Owned = @(),
    [string[]]$AllowedGenerated = @(),
    [string]$Base = 'HEAD',
    [string]$DoneMsg = '',
    [string]$NextMsg = '',
    [string]$Ops = 'C:\Users\ochak\agentops',
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_lane-common.ps1')

$laneDir = Join-Path $Ops "lanes\$Lane"
$snapDir = Join-Path $laneDir 'snapshots'
if (-not (Test-Path $snapDir)) { [void](New-Item -ItemType Directory -Path $snapDir -Force) }

# 0. v5: refuse an empty or whole-tree owned list explicitly (it would act like 'git add -A')
$ownedRefusal = Get-OwnedRefusal -Owned $Owned
if ($ownedRefusal) {
    Write-ProgressLine -LaneDir $laneDir -LaneId $Lane -Message "ERROR item ${Item}: SNAP FAIL: $ownedRefusal"
    Write-Output "SNAP FAIL: $ownedRefusal"
    exit 1
}

# 1. Collision guard before staging
[void](Assert-NoCollision -LaneDir $laneDir -LaneId $Lane -WorkDir $Work -Owned $Owned -AllowedGenerated $AllowedGenerated)

# 2. Rule C: never overwrite an existing item-NN.patch unless -Force
$nn = $Item.ToString('D2')
$patchPath = Join-Path $snapDir "item-$nn.patch"
if ((Test-Path $patchPath) -and -not $Force) {
    Write-Output "SNAP FAIL: $patchPath already exists (Rule C: never overwrite; pass -Force to override)"
    exit 1
}

# 3. Rule C: stage ONLY owned files (never add -A) and write --cached --binary --output patch
#    v5: owned entries under .devin/ (and a v5 lane's STAGE s0.expectedForeign) are skipped with a WARN line
$stagedCount = Invoke-StageOwnedFiles -WorkDir $Work -Owned $Owned -LaneDir $laneDir
$baseRef = if ($Base -and $Base -ne 'none') { $Base } else { 'HEAD' }
$diffRes = Invoke-HiddenProcess -FilePath 'git' -Arguments "diff --cached --binary --no-ext-diff --output=`"$patchPath`" $baseRef" -WorkingDirectory $Work
if ($diffRes.ExitCode -ne 0) {
    throw "git diff --cached failed (exit $($diffRes.ExitCode)): $($diffRes.Output)"
}
$patchBytes = if (Test-Path $patchPath) { (Get-Item $patchPath).Length } else { 0 }

# 4. Log DONE (and optional next START) to PROGRESS.log
if ($DoneMsg) {
    Write-ProgressLine -LaneDir $laneDir -LaneId $Lane -Message "DONE item ${Item}: $DoneMsg"
}
if ($NextMsg) {
    $nextItem = $Item + 1
    Write-ProgressLine -LaneDir $laneDir -LaneId $Lane -Message "START item ${nextItem}: $NextMsg"
}

$st = Invoke-HiddenProcess -FilePath 'git' -Arguments 'status --short' -WorkingDirectory $Work
$dirtyCount = @($st.Output -split "`r?`n" | Where-Object { $_ -ne '' }).Count
Write-Output "SNAP OK | patch=snapshots\item-$nn.patch (${patchBytes}B) | staged_owned=$stagedCount | dirty_files=$dirtyCount"
if ($st.Output.Trim()) {
    ($st.Output.Trim() -split "`r?`n") | Select-Object -First 20 | ForEach-Object { Write-Output $_ }
}
exit 0
