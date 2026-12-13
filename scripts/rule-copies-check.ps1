param(
    [switch]$Json
)

# Verify global CANON Rule K (Process Hygiene & Zero-Orphan Shutdown) across every agent root.
# Compatible with Windows PowerShell 5.1 and pwsh 7. ASCII-safe.

$ErrorActionPreference = 'Stop'

$standaloneCopies = @(
    'C:\Users\ochak\.agents\rules\process-hygiene.md',
    'C:\Users\ochak\.gemini\config\rules\process-hygiene.md',
    'C:\Users\ochak\.claude\rules\process-hygiene.md',
    'C:\Users\ochak\.devin\rules\process-hygiene.md'
)

$embeddedTargets = @(
    @{ Path = 'C:\Users\ochak\.gemini\GEMINI.md'; Patterns = @('Rule K', 'K1', 'K3', 'remote VM', 'PROCESSES:') },
    @{ Path = 'C:\Users\ochak\.agents\AGENTS.md'; Patterns = @('Rule K', 'K1', 'K3', 'remote VM', 'PROCESSES:') },
    @{ Path = 'C:\Users\ochak\.claude\CLAUDE.md'; Patterns = @('Rule K', 'K1', 'K3', 'remote VM', 'PROCESSES:') },
    @{ Path = 'C:\Users\ochak\.codex\AGENTS.md';  Patterns = @('Rule K', 'K1', 'K3', 'remote VM', 'PROCESSES:') },
    @{ Path = 'C:\Users\ochak\agentops\briefs\LANE-RULES-v2.md'; Patterns = @('## K\. Process hygiene', 'K1\.', 'K3\.', 'remote VM', 'PROCESSES:') },
    @{ Path = 'C:\Users\ochak\agentops\briefs\DELEGATION-BRIEF-v5.template.md'; Patterns = @('I1, K1 always win', 'PROCESSES:') },
    @{ Path = 'C:\Users\ochak\agentops\briefs\WORKER-PREFIX-v5.md'; Patterns = @('K1 ALWAYS WINS', 'remote VM', 'PROCESSES:') }
)

$failures = New-Object 'System.Collections.Generic.List[string]'
$hashes = @{}
$masterHash = $null

foreach ($p in $standaloneCopies) {
    if (-not (Test-Path -LiteralPath $p)) {
        $failures.Add("MISSING standalone rule: $p")
        continue
    }
    $h = (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash
    $hashes[$p] = $h
    if (-not $masterHash) { $masterHash = $h }
    elseif ($h -ne $masterHash) { $failures.Add("DRIFT standalone rule: $p ($($h.Substring(0,8)) != $($masterHash.Substring(0,8)))") }
}

foreach ($t in $embeddedTargets) {
    $p = $t.Path
    if (-not (Test-Path -LiteralPath $p)) {
        $failures.Add("MISSING embedded rule target: $p")
        continue
    }
    $raw = Get-Content -LiteralPath $p -Raw -Encoding UTF8
    foreach ($pat in $t.Patterns) {
        if ($raw -notmatch $pat) {
            $failures.Add("MISSING pattern '$pat' in $p")
        }
    }
}

$mechFiles = @(
    'C:\Users\ochak\agentops\scripts\lane-procs.ps1',
    'C:\Users\ochak\agentops\scripts\lane-init.ps1',
    'C:\Users\ochak\agentops\scripts\lane-verify.ps1'
)
foreach ($mf in $mechFiles) {
    if (-not (Test-Path -LiteralPath $mf)) { $failures.Add("MISSING mechanical guard: $mf") }
}

if ($Json) {
    [ordered]@{
        ok = ($failures.Count -eq 0)
        standalone_sha8 = if ($masterHash) { $masterHash.Substring(0,8) } else { '' }
        standalone_count = $standaloneCopies.Count
        embedded_count = $embeddedTargets.Count
        failures = @($failures)
    } | ConvertTo-Json -Depth 4
} else {
    if ($failures.Count -eq 0) {
        Write-Output "RULE-K CANON OK | standalone=$($standaloneCopies.Count)/$($standaloneCopies.Count) sha8=$($masterHash.Substring(0,8)) | embedded=$($embeddedTargets.Count)/$($embeddedTargets.Count) | mechanical=3/3"
    } else {
        Write-Output "RULE-K CANON FAIL ($($failures.Count) issues):"
        foreach ($f in $failures) { Write-Output "  - $f" }
    }
}

if ($failures.Count -gt 0) { exit 1 }
exit 0
