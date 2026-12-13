<#
.SYNOPSIS
    Automated 12-case selftest suite for check-brief-semantic.ps1 (Layer A preflight + Layer B SHA-256 receipt gate).
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$briefsDir = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$checker   = Join-Path $briefsDir 'check-brief-semantic.ps1'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

$tmp = Join-Path $env:TEMP ('semantic-selftest-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$ops = Join-Path $tmp 'ops'
$lane = 'demo-sem-t1'
$laneDir = Join-Path $ops "lanes\$lane"
New-Item -ItemType Directory -Force -Path $laneDir | Out-Null

function Get-Sha {
    param([string]$Path)
    $s = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($s.ComputeHash([IO.File]::ReadAllBytes($Path))).Replace('-', '').ToLowerInvariant()) }
    finally { $s.Dispose() }
}

function Run-Check {
    param([string]$Brief, [switch]$PreflightOnly, [switch]$RequireReceipt)
    $args = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $checker, $Brief, '-Ops', $ops)
    if ($PreflightOnly) { $args += '-PreflightOnly' }
    if ($RequireReceipt) { $args += '-RequireReceipt' }
    $out = (& powershell.exe @args 2>&1) -join "`n"
    return [pscustomobject]@{ Exit = $LASTEXITCODE; Out = $out }
}

$validFix = @'
# BRIEF v5 | demo-sem-t1 | turn 1 | FIX
> Issued: 2026-12-13 12:00 Europe/Sofia (CANON OK)

## 0b. Environment
- **Staged by:** `lane-stage.ps1` at 2026-12-13 12:00; receipt `<LANE>\STAGE.md` (sha256 12345678), profile `maps\demo\ENV.md` env_version 1.

## 1. Objective
- **Goal:** Fix null-guard crash on empty config load in parser.mjs.
- **Done when every AC row matches its expected result:**

| AC | Claim | Command | Expected |
|---|---|---|---|
| AC1 | Empty config returns default object without throwing | `node test/parser.test.mjs` | exit 0 and prints "parser ok" |

- **Out of scope:** CLI flags and unrelated modules.

## 2. Boundaries, Secrets & Collisions
- **Write (you own):** `src/parser.mjs, test/parser.test.mjs`, `<LANE>\*`
- **Read-only:** `src/config.mjs`

## 5. Execution
- **FIX**
  - **Item 1:** Reproduce at `<BASE>`.
'@

$briefFile = Join-Path $laneDir 'demo.worker.md'
[IO.File]::WriteAllText($briefFile, $validFix, $utf8NoBom)
$sha = Get-Sha $briefFile
$recPath = Join-Path $laneDir 'SEMANTIC.json'

function Write-Receipt {
    param([hashtable]$Overrides = @{})
    $base = [ordered]@{
        schema = 'agentops-semantic/1'
        lane = $lane
        brief_file = 'demo.worker.md'
        brief_sha256 = $sha
        stage_sha8 = '12345678'
        canon_verdict = 'CANON_OK'
        semantic_verdict = 'SEMANTIC_PASS'
        reviewer = [ordered]@{ type = 'AI_ASSISTED'; model = 'gemini-4-neon'; review_profile = 'FIX' }
        reviewed_at = '2026-12-13T12:05:00+02:00'
        checks = [ordered]@{ objective='PASS'; scope='PASS'; assumptions='PASS'; evidence='PASS'; testability='PASS'; safety_and_reversibility='PASS' }
        findings = @()
        approved_conditions = @()
        required_human_review = @()
        limitations = @('AI-assisted review is not proof of technical correctness.')
    }
    foreach ($k in $Overrides.Keys) { $base[$k] = $Overrides[$k] }
    [IO.File]::WriteAllText($recPath, ($base | ConvertTo-Json -Depth 6), $utf8NoBom)
}

$passed = 0; $failed = 0
function Assert-Case {
    param([string]$Name, [int]$ActualExit, [int]$ExpectExit, [string]$Out, [string]$MustMatch = '')
    $ok = ($ActualExit -eq $ExpectExit) -and (-not $MustMatch -or $Out -match $MustMatch)
    if ($ok) {
        $script:passed++
        Write-Output "PASS $Name"
    } else {
        $script:failed++
        Write-Output "FAIL $Name (exit=$ActualExit expect=$ExpectExit) :: $Out"
    }
}

try {
    # 1. Valid FIX brief preflight-only -> OK
    $r = Run-Check $briefFile -PreflightOnly
    Assert-Case 'T01-valid-preflight' $r.Exit 0 $r.Out 'SEMANTIC OK.*mode=preflight'

    # 2. Un-gated source brief (no CANON OK stamp) -> FAIL
    $ungated = Join-Path $laneDir 'raw.md'
    [IO.File]::WriteAllText($ungated, ($validFix -replace '(?m)^> Issued:.*\r?\n', ''), $utf8NoBom)
    $r = Run-Check $ungated -PreflightOnly
    Assert-Case 'T02-reject-ungated-raw' $r.Exit 1 $r.Out 'not a Canon-emitted worker brief'

    # 3. Weak AC Expected ("works") -> FAIL
    $weak = Join-Path $laneDir 'weak.worker.md'
    [IO.File]::WriteAllText($weak, $validFix.Replace('exit 0 and prints "parser ok"', 'works'), $utf8NoBom)
    $r = Run-Check $weak -PreflightOnly
    Assert-Case 'T03-reject-weak-ac' $r.Exit 1 $r.Out 'weak/non-observable Expected'

    # 4. Owned vs Read-only overlap -> FAIL
    $ov = Join-Path $laneDir 'overlap.worker.md'
    [IO.File]::WriteAllText($ov, $validFix.Replace('`src/config.mjs`', '`src/parser.mjs`'), $utf8NoBom)
    $r = Run-Check $ov -PreflightOnly
    Assert-Case 'T04-reject-owned-readonly-overlap' $r.Exit 1 $r.Out 'BOTH Write \(Owned\) and Read-only'

    # 5. Missing receipt when -RequireReceipt -> FAIL
    if (Test-Path $recPath) { Remove-Item $recPath -Force }
    $r = Run-Check $briefFile -RequireReceipt
    Assert-Case 'T05-missing-required-receipt' $r.Exit 1 $r.Out 'Missing required semantic receipt'

    # 6. Valid SEMANTIC_PASS receipt -> OK
    Write-Receipt
    $r = Run-Check $briefFile -RequireReceipt
    Assert-Case 'T06-valid-receipt-pass' $r.Exit 0 $r.Out 'SEMANTIC OK.*mode=receipt'

    # 7. Stale SHA-256 hash -> FAIL
    Write-Receipt @{ brief_sha256 = ('0' * 64) }
    $r = Run-Check $briefFile -RequireReceipt
    Assert-Case 'T07-reject-stale-hash' $r.Exit 1 $r.Out 'STALE RECEIPT'

    # 8. Wrong lane ID -> FAIL
    Write-Receipt @{ lane = 'other-lane' }
    $r = Run-Check $briefFile -RequireReceipt
    Assert-Case 'T08-reject-wrong-lane' $r.Exit 1 $r.Out 'lane mismatch'

    # 9. SEMANTIC_BLOCK -> FAIL
    Write-Receipt @{ semantic_verdict = 'SEMANTIC_BLOCK' }
    $r = Run-Check $briefFile -RequireReceipt
    Assert-Case 'T09-deny-semantic-block' $r.Exit 1 $r.Out 'SEMANTIC_BLOCK'

    # 10. Open MAJOR finding inside SEMANTIC_PASS (self-bypass attempt) -> FAIL
    Write-Receipt @{
        semantic_verdict = 'SEMANTIC_PASS'
        findings = @(@{ id='SEM-1'; severity='MAJOR'; category='SCOPE'; location='Sec 2'; finding='missing file'; required_action='add it'; owner='AUTHOR'; status='OPEN' })
    }
    $r = Run-Check $briefFile -RequireReceipt
    Assert-Case 'T10-deny-open-major-in-pass' $r.Exit 1 $r.Out 'Open BLOCKER/MAJOR'

    # 11. SEMANTIC_CONDITIONAL with AI self-approval -> FAIL
    Write-Receipt @{
        semantic_verdict = 'SEMANTIC_CONDITIONAL'
        findings = @(@{ id='SEM-2'; severity='MINOR'; category='ASSUMPTION'; location='Sec 3'; finding='minor note'; required_action='confirm'; owner='AUTHOR'; status='OPEN' })
        approved_conditions = @(@{ finding_id='SEM-2'; approved_by='gemini-4-neon'; approved_at='2026-12-13T12:06:00+02:00'; note='self ok' })
    }
    $r = Run-Check $briefFile -RequireReceipt
    Assert-Case 'T11-deny-ai-self-approval' $r.Exit 1 $r.Out 'unauthorized self-approval'

    # 12. SEMANTIC_CONDITIONAL with human approval (Xel) -> OK
    Write-Receipt @{
        semantic_verdict = 'SEMANTIC_CONDITIONAL'
        findings = @(@{ id='SEM-2'; severity='MINOR'; category='ASSUMPTION'; location='Sec 3'; finding='minor note'; required_action='confirm'; owner='AUTHOR'; status='OPEN' })
        approved_conditions = @(@{ finding_id='SEM-2'; approved_by='Xel'; approved_at='2026-12-13T12:06:00+02:00'; note='accepted' })
    }
    $r = Run-Check $briefFile -RequireReceipt
    Assert-Case 'T12-allow-human-approved-conditional' $r.Exit 0 $r.Out 'SEMANTIC OK'
} finally {
    if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Output "SEMANTIC SELFTEST: $passed/$($passed + $failed) passed"
if ($failed -gt 0) { exit 1 }
exit 0
