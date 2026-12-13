param(
    [Parameter(Mandatory)][string]$Lane,
    [Parameter(Mandatory)][string]$Work,
    [string]$Base = '',          # Recommended: expected <BASE> SHA (short or full); mismatch -> exit 4
    [string]$Identity = '',      # Optional: e.g. "Antigravity, Gemini 4 Neon" (logged in START line)
    [string]$Ops = 'C:\Users\ochak\agentops',
    [string]$Gate = '',          # Optional: "C:\path\file" or "C:\path\file::regex"; missing -> exit 2
    [string]$GateReason = 'prerequisite missing'
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_lane-common.ps1')

$laneDir  = Join-Path $Ops "lanes\$Lane"
$outDir   = Join-Path $laneDir 'out'
$homeDir  = Join-Path $outDir 'home'
$scrDir   = Join-Path $laneDir 'scripts'
$snapDir  = Join-Path $laneDir 'snapshots'
$trashDir = Join-Path $laneDir 'trash'
foreach ($d in @($laneDir, $outDir, $homeDir, $scrDir, $snapDir, $trashDir)) {
    if (-not (Test-Path $d)) { [void](New-Item -ItemType Directory -Path $d -Force) }
}

# Start gate 1: Verify HEAD == <BASE>
$headRes = Invoke-HiddenProcess -FilePath 'git' -Arguments 'rev-parse HEAD' -WorkingDirectory $Work
$headSha = $headRes.Output.Trim()
if ($Base -and $Base -ne 'none') {
    $baseRes = Invoke-HiddenProcess -FilePath 'git' -Arguments "rev-parse --verify `"$Base^{commit}`"" -WorkingDirectory $Work
    $expectedSha = $baseRes.Output.Trim()
    if ($headRes.ExitCode -ne 0 -or $baseRes.ExitCode -ne 0 -or $headSha -ne $expectedSha) {
        Write-ProgressLine -LaneDir $laneDir -LaneId $Lane -Message "ERROR item 0: BLOCKED: base mismatch (HEAD=$headSha expected=$Base)"
        Write-Output "BLOCKED: base mismatch (HEAD=$headSha, expected=$Base)"
        exit 4
    }
}

# Start gate 2: Prerequisite file / regex
if ($Gate -and $Gate -ne 'none') {
    $parts = $Gate -split '::', 2
    $gateFile = $parts[0]
    $gateRegex = if ($parts.Count -eq 2) { $parts[1] } else { '' }
    $ok = (Test-Path $gateFile)
    if ($ok -and $gateRegex) {
        $ok = [bool](Select-String -Path $gateFile -Pattern $gateRegex -Quiet)
    }
    if (-not $ok) {
        Write-ProgressLine -LaneDir $laneDir -LaneId $Lane -Message "PARKED item 0: WAITING: $GateReason"
        Write-Output "WAITING: $GateReason (gate: $Gate)"
        exit 2
    }
}

# Start gate 3: Baseline git status (out\S0.txt, -uall prevents collapsed dir expansion collisions) + Rule C snapshots\item-00.patch
$st = Invoke-HiddenProcess -FilePath 'git' -Arguments 'status --short --untracked-files=all' -WorkingDirectory $Work
$s0Path = Join-Path $outDir 'S0.txt'
[System.IO.File]::WriteAllText($s0Path, $st.Output, $script:Utf8NoBom)

$p0Path = Join-Path $snapDir 'item-00.patch'
$diffRes = Invoke-HiddenProcess -FilePath 'git' -Arguments "diff --binary --no-ext-diff --output=`"$p0Path`" HEAD" -WorkingDirectory $Work
if ($diffRes.ExitCode -ne 0) {
    throw "git diff for item-00.patch failed (exit $($diffRes.ExitCode)): $($diffRes.Output)"
}
$p0Bytes = if (Test-Path $p0Path) { (Get-Item $p0Path).Length } else { 0 }

# Rule K baseline process snapshot (best-effort)
$procsScript = Join-Path $PSScriptRoot 'lane-procs.ps1'
if (Test-Path -LiteralPath $procsScript) {
    try { [void](& $procsScript -Mode Snapshot -Lane $Lane -Work $Work -Ops $Ops) } catch { }
}

$idTag = if ($Identity) { " ($Identity)" } else { '' }
Write-ProgressLine -LaneDir $laneDir -LaneId $Lane -Message "START item 0: hi$idTag, rules v2 and brief read."

$shortHead = if ($headSha.Length -ge 7) { $headSha.Substring(0, 7) } else { $headSha }
$s0Count = @($st.Output -split "`r?`n" | Where-Object { $_ -ne '' }).Count
Write-Output "INIT OK | lane=$Lane | head=$shortHead | S0=out\S0.txt ($s0Count lines) | patch0=snapshots\item-00.patch (${p0Bytes}B) | home=$homeDir"
