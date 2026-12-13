<#
.SYNOPSIS
    Deterministic Pre-Flight Anti-Ambush Linter (0 LLM tokens).
    Scans READ-ONLY test files in <Work> for hardcoded counts, category allowlists, or feature-flag assertions
    that conflict with the upcoming brief BEFORE a worker burns a 1-minute 0-edit turn hitting Rule I3.
.EXAMPLE
    powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\Users\ochak\agentops\scripts\check-test-ambush.ps1" -Work "C:\lab\isport-wt\site-redesign-t1" -Brief "C:\Users\ochak\agentops\briefs\isport-site-redesign-t4b-gemini-brief.worker.md"
#>
param(
    [Parameter(Mandatory)][string]$Work,
    [Parameter(Mandatory)][string]$Brief,
    [switch]$FailOnAmbush
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $Work -PathType Container)) { throw "Work directory not found: $Work" }
if (-not (Test-Path -LiteralPath $Brief -PathType Leaf)) { throw "Brief file not found: $Brief" }

$workFull  = (Resolve-Path -LiteralPath $Work).Path
$briefText = [System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $Brief).Path, [System.Text.Encoding]::UTF8)

# 1. Extract Owned paths from Section 2 Write line
$ownedSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
$sec2 = [regex]::Match($briefText, '(?ms)^## 2\. .*?(?=^## \S+\. |\z)').Value
$writeLine = [regex]::Match($sec2, '(?m)^-\s+\*\*Write[^:]*:\*\*\s*(.+)$')
if ($writeLine.Success) {
    foreach ($m in [regex]::Matches($writeLine.Groups[1].Value, '`([^`]+)`')) {
        foreach ($piece in ($m.Groups[1].Value -split ',')) {
            $n = $piece.Trim().Replace('\', '/').TrimStart('./').TrimEnd('/').ToLowerInvariant()
            if ($n) { [void]$ownedSet.Add($n) }
        }
    }
}

# 2. Extract brief intent signals (what kind of state the brief intentionally changes)
$sec1 = [regex]::Match($briefText, '(?ms)^## 1\. .*?(?=^## \S+\. |\z)').Value
$sec5 = [regex]::Match($briefText, '(?ms)^## 5\. .*?(?=^## \S+\. |\z)').Value
$intent = "$sec1`n$sec5"

$addsItems     = ($intent -match '(?i)\b(ingest|crawl|add\s+\d+|new\s+skus?|products?\s+ingested|add\s+all\s+\d+|seed\s+\d+)\b')
$addsCategory  = ($intent -match '(?i)\b(5th\s+category|new\s+category|category\s+allowlist|categories\s+\()\b')
$flipsEnabled  = ($intent -match '(?i)\b(enabled\s*[=:]\s*true|flip\s+\w+\.enabled|enable\s+sportkapt|feature[- ]flag)\b')

# Extract specific brand/slug tokens mentioned near ingest/enable
$targetSlugs = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($m in [regex]::Matches($intent, '(?i)(?:brand\s*=\s*"|enable\s+|ingest\s+|crawl\s+|flip\s+)([a-z0-9][a-z0-9_-]{2,24})')) {
    $sl = $m.Groups[1].Value.ToLowerInvariant()
    if ($sl -notin @('all','the','new','and','for','into','from','with','data','test','tests','file','files')) {
        [void]$targetSlugs.Add($sl)
    }
}

# 3. Discover all test files in <Work> (skip node_modules/.git/.venv/dist/webroot)
$skipRx = '\\(\.git|\.devin|node_modules|\.venv|venv|dist|build|webroot|out|__pycache__)\\'
$testFiles = Get-ChildItem -LiteralPath $workFull -Recurse -File -ErrorAction SilentlyContinue | Where-Object {
    $_.FullName -notmatch $skipRx -and (
        $_.Name -match '\.test\.(m?js|cjs|ts|tsx)$' -or
        $_.Name -match '^test_.*\.(m?js|py)$'
    )
}

$findings = New-Object 'System.Collections.Generic.List[object]'
$scanned = 0

foreach ($tf in $testFiles) {
    $rel = $tf.FullName.Substring($workFull.Length).TrimStart('\', '/').Replace('\', '/').ToLowerInvariant()
    if ($ownedSet.Contains($rel)) { continue }
    $scanned++
    $lines = [System.IO.File]::ReadAllLines($tf.FullName, [System.Text.Encoding]::UTF8)
    for ($i = 0; $i -lt $lines.Length; $i++) {
        $ln = $lines[$i]
        $lineNo = $i + 1

        # AMB01: Hardcoded exact total/baseline count >= 20 when brief adds/ingests items
        if ($addsItems -and $ln -match 'assert\.(?:strict)?equal\s*\([^,]*\.(?:length|count)\s*,\s*([1-9]\d{2,})') {
            $findings.Add([pscustomobject]@{ Code='AMB01'; File=$rel; Line=$lineNo; Reason="Hardcoded exact count ($($Matches[1])) in READ-ONLY test while brief ingests/adds items"; Snippet=$ln.Trim() })
        }

        # AMB02: Feature-flag enabled === false assertion when brief flips a flag to true
        if ($flipsEnabled -and $ln -match '(?:assert\.(?:strict)?equal\s*\([^)]*\.enabled\s*,\s*false|enabled\s*===\s*false)') {
            $findings.Add([pscustomobject]@{ Code='AMB02'; File=$rel; Line=$lineNo; Reason='READ-ONLY test asserts enabled===false while brief enables a feature/brand'; Snippet=$ln.Trim() })
        }

        # AMB03: Hardcoded category allowlist array when brief adds a category
        if ($addsCategory -and $ln -match '\[\s*["'']play["'']\s*,[^\]]+\]\.includes\s*\(') {
            $findings.Add([pscustomobject]@{ Code='AMB03'; File=$rel; Line=$lineNo; Reason='Hardcoded category allowlist in READ-ONLY test while brief adds a category'; Snippet=$ln.Trim() })
        }

        # AMB04: Explicit 0-SKU / doesNotMatch assertion on a brand slug the brief is activating/ingesting
        foreach ($sl in $targetSlugs) {
            if ($ln -match "(?i)(?:doesNotMatch|===?\s*0).*$([regex]::Escape($sl))|$([regex]::Escape($sl)).*(?:doesNotMatch|0\s*SKU|enabled\s*===\s*false)") {
                $findings.Add([pscustomobject]@{ Code='AMB04'; File=$rel; Line=$lineNo; Reason="READ-ONLY test asserts absence/disabled state for '$sl'"; Snippet=$ln.Trim() })
            }
        }
    }
}

if ($findings.Count -eq 0) {
    Write-Output "AMBUSH OK | scanned=$scanned read-only test files | warnings=0"
    exit 0
}

Write-Output "AMBUSH WARN | scanned=$scanned read-only test files | findings=$($findings.Count) (pre-authorize in Owned + Rule I2 OBSOLETE before launch if intentional)"
foreach ($f in ($findings | Select-Object -First 25)) {
    $snip = if ($f.Snippet.Length -gt 110) { $f.Snippet.Substring(0, 110) + '...' } else { $f.Snippet }
    Write-Output "  [$($f.Code)] $($f.File):$($f.Line) -- $($f.Reason)"
    Write-Output "      $snip"
}
if ($FailOnAmbush) { exit 2 }
exit 0
