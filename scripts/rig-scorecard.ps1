<#
.SYNOPSIS
    AgentOps Rig Telemetry Scorecard (Angle #6) — 1-second KPI dashboard across all sessions in the last N hours.
.EXAMPLE
    powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\Users\ochak\agentops\scripts\rig-scorecard.ps1" -Hours 12
#>
param(
    [int]$Hours = 12,
    [string]$Ops = 'C:\Users\ochak\agentops'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$brainRoot = 'C:\Users\ochak\.gemini\antigravity\brain'
$statePath = Join-Path $Ops 'orchestrator\state.json'
$laneById = @{}
if (Test-Path -LiteralPath $statePath) {
    $st = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($st.sessions) {
        foreach ($p in $st.sessions.PSObject.Properties) {
            $laneById[$p.Name] = [string]$p.Value.lane
        }
    }
}

$cutoff = (Get-Date).AddHours(-$Hours)
$rows = New-Object 'System.Collections.Generic.List[object]'

foreach ($dir in (Get-ChildItem -LiteralPath $brainRoot -Directory | Where-Object { $_.LastWriteTime -gt $cutoff } | Sort-Object LastWriteTime)) {
    $tr = Join-Path $dir.FullName '.system_generated\logs\transcript.jsonl'
    if (-not (Test-Path -LiteralPath $tr -PathType Leaf)) { continue }
    $calls = 0; $inTok = 0L; $cacheTok = 0L; $outTok = 0L; $peakCtx = 0L
    $reads = 0; $edits = 0; $cmds = 0; $model = ''
    foreach ($ln in [System.IO.File]::ReadLines($tr)) {
        if ($ln.IndexOf('"PLANNER_RESPONSE"', [System.StringComparison]::Ordinal) -lt 0) { continue }
        $o = $ln | ConvertFrom-Json
        $calls++
        $i  = if ($o.PSObject.Properties['input_tokens'] -and $o.input_tokens) { [long]$o.input_tokens } else { 0L }
        $c  = if ($o.PSObject.Properties['cache_read_tokens'] -and $o.cache_read_tokens) { [long]$o.cache_read_tokens } else { 0L }
        $ou = if ($o.PSObject.Properties['output_tokens'] -and $o.output_tokens) { [long]$o.output_tokens } else { 0L }
        $inTok += $i; $cacheTok += $c; $outTok += $ou
        if (($i + $c) -gt $peakCtx) { $peakCtx = $i + $c }
        if ($o.PSObject.Properties['model'] -and $o.model) { $model = [string]$o.model }
        if ($o.PSObject.Properties['tool_calls'] -and $o.tool_calls) {
            foreach ($tc in $o.tool_calls) {
                switch ([string]$tc.name) {
                    'read_file'   { $reads++ }
                    'edit_file'   { $edits++ }
                    'write_file'  { $edits++ }
                    'run_command' { $cmds++ }
                }
            }
        }
    }
    if ($calls -lt 2) { continue }
    $totIn = $inTok + $cacheTok
    $hitPct = if ($totIn -gt 0) { [math]::Round(100.0 * $cacheTok / $totIn, 1) } else { 0.0 }
    $lane = if ($laneById.ContainsKey($dir.Name)) { $laneById[$dir.Name] } else { '-' }
    $rows.Add([pscustomobject]@{
        Id       = $dir.Name.Substring(0,8)
        Lane     = $lane
        Model    = $model
        Calls    = $calls
        PeakCtx  = $peakCtx
        Uncached = $inTok
        CacheHit = $hitPct
        Out      = $outTok
        Reads    = $reads
        Edits    = $edits
        Cmds     = $cmds
    })
}

Write-Output "=== AGENTOPS RIG SCORECARD (last ${Hours}h | $(Get-Date -Format 'yyyy-MM-dd HH:mm') Europe/Sofia) ==="
Write-Output ("{0,-8} | {1,-30} | {2,-22} | {3,4} | {4,7} | {5,8} | {6,5} | {7,6} | R/E/C" -f 'Session','Lane','Model','Call','PeakCtx','Uncached','Hit%','Out')
Write-Output ('-' * 116)
foreach ($r in $rows) {
    $lnShort = if ($r.Lane.Length -gt 30) { $r.Lane.Substring(0, 30) } else { $r.Lane }
    $mShort  = if ($r.Model.Length -gt 22) { $r.Model.Substring(0, 22) } else { $r.Model }
    Write-Output ("{0,-8} | {1,-30} | {2,-22} | {3,4} | {4,7:N0} | {5,8:N0} | {6,4:N1}% | {7,6:N0} | {8}/{9}/{10}" -f $r.Id,$lnShort,$mShort,$r.Calls,$r.PeakCtx,$r.Uncached,$r.CacheHit,$r.Out,$r.Reads,$r.Edits,$r.Cmds)
}

$workers = @($rows | Where-Object { $_.Lane -ne '-' })
if ($workers.Count -gt 0) {
    $avgPeak = [math]::Round(($workers | Measure-Object PeakCtx -Average).Average)
    $avgUnc  = [math]::Round(($workers | Measure-Object Uncached -Average).Average)
    $avgHit  = [math]::Round(($workers | Measure-Object CacheHit -Average).Average, 1)
    $wasted  = @($workers | Where-Object { $_.Edits -le 2 -and $_.Calls -le 12 }).Count
    Write-Output ('-' * 116)
    Write-Output ("WORKERS SUMMARY: count=$($workers.Count) | avg_peak_ctx=$($avgPeak.ToString('N0')) | avg_uncached=$($avgUnc.ToString('N0')) | avg_cache_hit=${avgHit}% | zero_edit_stalls=$wasted")
}
exit 0
