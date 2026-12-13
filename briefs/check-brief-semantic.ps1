<#
.SYNOPSIS
    Independent Semantic Verification Gate (Layer A preflight + Layer B SHA-256 receipt check) for AgentOps v5 briefs.

.DESCRIPTION
    Preserves check-brief-v5.ps1 untouched as the deterministic CANON gate.
    Reads ONLY the emitted canonical worker brief (<name>.worker.md), never an un-gated source draft:
      - Layer A (Deterministic Semantic Preflight, 0 tokens):
          1. Requires "> Issued: ... (CANON OK)" stamp (proves Canon ran first).
          2. Validates non-vague Goal, unique AC IDs, concrete observable AC Expected oracles, explicit Out of scope.
          3. Validates Owned vs Read-only path sets do not overlap.
          4. Validates Kind-specific semantic invariants (FIX/REVIEW/DESIGN/RESEARCH/DEPLOY).
      - Layer B (Machine-Readable Receipt Gate, <LANE>\SEMANTIC.json):
          Runs automatically when SEMANTIC.json exists, when KIND is DEPLOY/DESIGN (unless -PreflightOnly), or when -RequireReceipt is set.
          Verifies schema=agentops-semantic/1, exact SHA-256 match against .worker.md (rejects stale receipts),
          lane & review_profile match, canon_verdict=CANON_OK, zero OPEN BLOCKER/MAJOR findings,
          refuses SEMANTIC_BLOCK / SEMANTIC_REVIEW_REQUIRED, and requires non-AI owner approval for SEMANTIC_CONDITIONAL.

    Runs under Windows PowerShell 5.1 and pwsh 7. ASCII only.

.EXAMPLE
    powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\Users\ochak\agentops\briefs\check-brief-semantic.ps1" "<brief>.worker.md"
    powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\Users\ochak\agentops\briefs\check-brief-semantic.ps1" "<brief>.worker.md" -RequireReceipt
#>
param(
    [Parameter(Mandatory = $true, Position = 0)][string]$BriefPath,
    [string]$ReceiptPath = '',
    [string]$Ops = 'C:\Users\ochak\agentops',
    [switch]$PreflightOnly,
    [switch]$RequireReceipt
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-Sha256Hex {
    param([string]$Path)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash([System.IO.File]::ReadAllBytes($Path))
    } finally {
        $sha.Dispose()
    }
    return ([System.BitConverter]::ToString($hash).Replace('-', '').ToLowerInvariant())
}

function Get-Prop {
    param($Obj, [string]$Path)
    $cur = $Obj
    foreach ($part in $Path.Split('.')) {
        if ($null -eq $cur -or $cur -is [string]) { return $null }
        $p = $cur.PSObject.Properties[$part]
        if ($null -eq $p) { return $null }
        $cur = $p.Value
    }
    return $cur
}

function Get-Section {
    param([string]$Text, [string]$Num)
    $m = [regex]::Match($Text, '(?ms)^## ' + [regex]::Escape($Num) + '\. .*?(?=^## \S+\. |\z)')
    if ($m.Success) { return $m.Value }
    return ''
}

function Parse-PathTokens {
    param([string]$Line)
    $set = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($m in [regex]::Matches($Line, '`([^`]+)`')) {
        foreach ($piece in ($m.Groups[1].Value -split ',')) {
            $n = $piece.Trim().Replace('\', '/').TrimStart('./').TrimEnd('/').ToLowerInvariant()
            if ($n -and $n -notin @('<lane>/*', '<lane>', 'none', 'n/a', 'rest of <work>')) {
                [void]$set.Add($n)
            }
        }
    }
    return ,$set
}

if (-not (Test-Path -LiteralPath $BriefPath)) {
    Write-Output "SEMANTIC FAIL: brief file not found: $BriefPath"
    exit 1
}

$fullBrief = (Resolve-Path -LiteralPath $BriefPath).Path
$briefName = [System.IO.Path]::GetFileName($fullBrief)
$briefSha  = Get-Sha256Hex $fullBrief
$text      = [System.IO.File]::ReadAllText($fullBrief, [System.Text.Encoding]::UTF8)

$errors   = New-Object 'System.Collections.Generic.List[string]'
$warnings = New-Object 'System.Collections.Generic.List[string]'

# ==============================================================================
# LAYER A: Deterministic Semantic Preflight (0 LLM tokens)
# ==============================================================================

# A1. Must be an emitted CANON OK worker brief
if ($text -notmatch '(?m)^> Issued: [^\r\n]*\(CANON OK\)') {
    $errors.Add('Input is not a Canon-emitted worker brief (missing "> Issued: ... (CANON OK)" stamp); run check-brief-v5.ps1 first and pass the .worker.md file')
}

# A2. Extract header LANE_ID + KIND (accepts v5 and v4.x)
$hdr = [regex]::Match($text, '(?m)^# BRIEF v(?:5|4(?:\.[12])?) \| ([^|\r\n]+) \| turn (\d+) \| (FIX|REVIEW|DESIGN|RESEARCH|DEPLOY)\s*$')
$laneId = ''
$kind   = ''
if (-not $hdr.Success) {
    $errors.Add('Cannot parse BRIEF header (# BRIEF v5 | <LANE_ID> | turn <N> | <KIND>)')
} else {
    $laneId = $hdr.Groups[1].Value.Trim()
    $kind   = $hdr.Groups[3].Value.ToUpperInvariant()
}

$stageSha8 = ''
$stMatch = [regex]::Match($text, 'STAGE\.md\s*\(sha256\s+([0-9a-fA-F]{8})\)')
if ($stMatch.Success) { $stageSha8 = $stMatch.Groups[1].Value.ToLowerInvariant() }

# A3. Objective & Out of scope checks (Section 1)
$sec1 = Get-Section $text '1'
$goalMatch = [regex]::Match($sec1, '(?m)^-\s+\*\*Goal:\*\*\s*(.+)$')
if (-not $goalMatch.Success -or -not $goalMatch.Groups[1].Value.Trim()) {
    $errors.Add('Section 1 missing non-empty Goal statement')
} else {
    $goal = $goalMatch.Groups[1].Value.Trim()
    if ($goal.Length -lt 15 -or $goal -match '^(?i)(tbd|todo|fix it|make .* realistic|look into|improve things)\.?$') {
        $errors.Add("Section 1 Goal is too vague/non-operational: `"$goal`"")
    }
}

$oosMatch = [regex]::Match($sec1, '(?m)^-\s+\*\*Out of scope:\*\*\s*(.+)$')
if (-not $oosMatch.Success -or $oosMatch.Groups[1].Value.Trim() -match '^(?i)(tbd|todo|\.\.\.)?$') {
    $errors.Add('Section 1 missing explicit Out of scope boundary')
}

# A4. Acceptance criteria table: >=1 row, unique IDs, non-empty Command + concrete Expected oracle (supports AC1, R1, H1, W1, etc.)
$acRows = [regex]::Matches($sec1, '(?m)^\|\s*([A-Z]{1,4}\d+[a-z0-9-]*)\s*\|\s*([^|]*)\|\s*([^|]*)\|\s*([^|]*)\|')
if ($acRows.Count -eq 0) {
    $errors.Add('Section 1 has no structured AC table rows (| AC1 | Claim | Command | Expected |)')
} else {
    $seenAcs = New-Object 'System.Collections.Generic.HashSet[string]'
    $weakExpectedRe = '^(?i)(works|working|passes|pass|ok|good|better|clean|realistic|improved|done|tbd|todo|yes|fixed)\.?$'
    foreach ($r in $acRows) {
        $acId  = $r.Groups[1].Value.Trim()
        $claim = $r.Groups[2].Value.Trim()
        $cmd   = $r.Groups[3].Value.Trim().Trim('`')
        $exp   = $r.Groups[4].Value.Trim()
        if (-not $seenAcs.Add($acId)) { $errors.Add("Duplicate AC id in Section 1: $acId") }
        if (-not $claim) { $errors.Add("$acId has empty Claim") }
        if (-not $cmd -or $cmd -match '^(?i)(tbd|todo|n/a|none)$') { $errors.Add("$acId has missing/placeholder verification Command") }
        if (-not $exp -or $exp -match $weakExpectedRe) {
            $errors.Add("$acId has weak/non-observable Expected oracle (`"$exp`"); specify exact exit code, output, count, or assertion")
        }
    }
}

# A5. Owned vs Read-only overlap check (Section 2)
$sec2 = Get-Section $text '2'
$writeLine = [regex]::Match($sec2, '(?m)^-\s+\*\*Write[^:]*:\*\*\s*(.+)$')
$roLine    = [regex]::Match($sec2, '(?m)^-\s+\*\*Read-only:\*\*\s*(.+)$')
if ($writeLine.Success -and $roLine.Success) {
    $ownedTokens = Parse-PathTokens $writeLine.Groups[1].Value
    $roTokens    = Parse-PathTokens $roLine.Groups[1].Value
    foreach ($p in $ownedTokens) {
        if ($roTokens.Contains($p)) {
            $errors.Add("Section 2 conflict: path `"$p`" appears in BOTH Write (Owned) and Read-only")
        }
    }
}

# A6. Kind-specific deterministic preflight
$sec5 = Get-Section $text '5'
switch ($kind) {
    'DEPLOY' {
        if ($sec5 -notmatch 'Deploy allowed:\s*yes\s*\(Xel,\s*\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}\)') {
            $errors.Add('DEPLOY preflight: missing explicit "Deploy allowed: yes (Xel, YYYY-MM-DD HH:mm)" authorization line')
        }
        if ($sec5 -notmatch 'lane-setaside\.ps1') {
            $errors.Add('DEPLOY preflight: missing lane-setaside.ps1 clean-checkout & restore step')
        }
        if ($sec5 -notmatch '(?i)health check') {
            $errors.Add('DEPLOY preflight: missing post-deploy health check step')
        }
    }
    'DESIGN' {
        if ($sec5 -notmatch '(?i)(>=2 options|two options|at least two)') {
            $errors.Add('DESIGN preflight: missing requirement for >=2 options with trade-offs')
        }
        if ($sec5 -notmatch '(?i)no code changes|Read-only') {
            $errors.Add('DESIGN preflight: missing explicit read-only / no-code-changes boundary')
        }
    }
    'REVIEW' {
        if ($sec5 -notmatch 'VERDICT:\s*INSTALL' -or $sec5 -notmatch 'VERDICT:\s*FIX FIRST') {
            $errors.Add('REVIEW preflight: missing VERDICT: INSTALL / VERDICT: FIX FIRST contract')
        }
        if ($sec5 -notmatch '(?i)mutation') {
            $errors.Add('REVIEW preflight: missing mutation-check requirement')
        }
    }
    'RESEARCH' {
        if ($sec5 -notmatch '(?i)UNKNOWN') {
            $errors.Add('RESEARCH preflight: missing explicit UNKNOWN marking requirement')
        }
    }
}

# ==============================================================================
# LAYER B: Machine-Readable Receipt Gate (<LANE>\SEMANTIC.json)
# ==============================================================================
if (-not $ReceiptPath -and $laneId) {
    $ReceiptPath = Join-Path $Ops "lanes\$laneId\SEMANTIC.json"
}

$receiptExists = [bool]($ReceiptPath -and (Test-Path -LiteralPath $ReceiptPath))
$mustHaveReceipt = $false
if (-not $PreflightOnly) {
    if ($RequireReceipt -or $kind -in @('DEPLOY', 'DESIGN')) {
        $mustHaveReceipt = $true
    }
}

$mode = 'preflight'
if (-not $PreflightOnly -and ($mustHaveReceipt -or $receiptExists)) {
    $mode = 'receipt'
    if (-not $receiptExists) {
        $errors.Add("Missing required semantic receipt for KIND=$kind`: $ReceiptPath (run semantic reviewer on $briefName)")
    } else {
        $rec = $null
        try {
            $rec = [System.IO.File]::ReadAllText($ReceiptPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        } catch {
            $errors.Add("SEMANTIC.json is not valid JSON ($ReceiptPath): $($_.Exception.Message)")
        }

        if ($null -ne $rec) {
            # B1. Schema & provenance binding
            if ([string](Get-Prop $rec 'schema') -ne 'agentops-semantic/1') {
                $errors.Add("SEMANTIC.json schema must be 'agentops-semantic/1' (got '$(Get-Prop $rec 'schema')')")
            }
            if ([string](Get-Prop $rec 'canon_verdict') -ne 'CANON_OK') {
                $errors.Add("SEMANTIC.json canon_verdict must be 'CANON_OK'")
            }
            $recLane = [string](Get-Prop $rec 'lane')
            if ($laneId -and $recLane -ne $laneId) {
                $errors.Add("SEMANTIC.json lane mismatch: receipt='$recLane' != brief='$laneId'")
            }
            $recFile = [string](Get-Prop $rec 'brief_file')
            if ($recFile -and ([System.IO.Path]::GetFileName($recFile) -ne $briefName)) {
                $errors.Add("SEMANTIC.json brief_file mismatch: receipt='$recFile' != brief='$briefName'")
            }
            $recSha = ([string](Get-Prop $rec 'brief_sha256')).ToLowerInvariant()
            if ($recSha -ne $briefSha) {
                $errors.Add("STALE RECEIPT: SEMANTIC.json brief_sha256 ($recSha) != current $briefName sha256 ($briefSha); rerun semantic review")
            }
            $recStage = [string](Get-Prop $rec 'stage_sha8')
            if ($stageSha8 -and $recStage -and ($recStage.ToLowerInvariant() -ne $stageSha8)) {
                $errors.Add("STALE RECEIPT: SEMANTIC.json stage_sha8 ($recStage) != brief STAGE_SHA8 ($stageSha8)")
            }

            # B2. Reviewer identity & profile match
            $revType = [string](Get-Prop $rec 'reviewer.type')
            $revModel = [string](Get-Prop $rec 'reviewer.model')
            $revProf = ([string](Get-Prop $rec 'reviewer.review_profile')).ToUpperInvariant()
            if ($revType -notin @('AI_ASSISTED', 'HUMAN', 'HYBRID')) {
                $errors.Add("SEMANTIC.json reviewer.type invalid: '$revType'")
            }
            if (-not $revModel) { $errors.Add('SEMANTIC.json reviewer.model is required') }
            if ($kind -and $revProf -ne $kind) {
                $errors.Add("SEMANTIC.json review_profile ($revProf) != brief KIND ($kind)")
            }
            if (-not [string](Get-Prop $rec 'reviewed_at')) {
                $errors.Add('SEMANTIC.json reviewed_at timestamp is required')
            }

            # B3. Required 6 checks object
            foreach ($ck in @('objective', 'scope', 'assumptions', 'evidence', 'testability', 'safety_and_reversibility')) {
                $val = [string](Get-Prop $rec "checks.$ck")
                if ($val -notin @('PASS', 'FAIL', 'NA')) {
                    $errors.Add("SEMANTIC.json checks.$ck must be PASS|FAIL|NA (got '$val')")
                }
            }

            # B4. Verdict & findings enforcement (AI may never self-approve BLOCKER/MAJOR or unresolved conditions)
            $verdict = [string](Get-Prop $rec 'semantic_verdict')
            $findings = @(Get-Prop $rec 'findings')
            $approved = @(Get-Prop $rec 'approved_conditions')
            $approvedById = @{}
            foreach ($ac in $approved) {
                if ($null -eq $ac) { continue }
                $fid = [string](Get-Prop $ac 'finding_id')
                $aby = [string](Get-Prop $ac 'approved_by')
                $aat = [string](Get-Prop $ac 'approved_at')
                if ($fid) { $approvedById[$fid] = @{ by = $aby; at = $aat } }
            }

            $openBlockers = New-Object 'System.Collections.Generic.List[string]'
            $openMinors   = New-Object 'System.Collections.Generic.List[string]'
            foreach ($f in $findings) {
                if ($null -eq $f) { continue }
                $fid  = [string](Get-Prop $f 'id')
                $sev  = ([string](Get-Prop $f 'severity')).ToUpperInvariant()
                $stat = ([string](Get-Prop $f 'status')).ToUpperInvariant()
                if ($stat -eq 'OPEN') {
                    if ($sev -in @('BLOCKER', 'MAJOR')) { $openBlockers.Add("$fid($sev)") }
                    elseif ($sev -eq 'MINOR') { $openMinors.Add($fid) }
                }
            }

            if ($openBlockers.Count -gt 0) {
                $errors.Add("Open BLOCKER/MAJOR findings prevent dispatch: $($openBlockers -join ', ')")
            }

            switch ($verdict) {
                'SEMANTIC_PASS' {
                    # Allowed only when openBlockers == 0 (already checked above)
                }
                'SEMANTIC_CONDITIONAL' {
                    if ($openMinors.Count -eq 0 -and $approved.Count -eq 0) {
                        $errors.Add('SEMANTIC_CONDITIONAL requires at least one named condition in findings or approved_conditions')
                    }
                    foreach ($mid in $openMinors) {
                        if (-not $approvedById.ContainsKey($mid)) {
                            $errors.Add("SEMANTIC_CONDITIONAL: unresolved condition $mid has no approved_conditions entry")
                        } else {
                            $ap = $approvedById[$mid]
                            if (-not $ap.by -or -not $ap.at) {
                                $errors.Add("SEMANTIC_CONDITIONAL: approval for $mid missing approved_by or approved_at")
                            } elseif ($ap.by -eq $revModel -or $ap.by -match '^(?i)(ai|assistant|reviewer|auto|self)$') {
                                $errors.Add("SEMANTIC_CONDITIONAL: unauthorized self-approval for $mid (approved_by='$($ap.by)')")
                            }
                        }
                    }
                }
                'SEMANTIC_BLOCK' {
                    $errors.Add('Dispatch denied: semantic_verdict is SEMANTIC_BLOCK')
                }
                'SEMANTIC_REVIEW_REQUIRED' {
                    $errors.Add('Dispatch denied: semantic_verdict is SEMANTIC_REVIEW_REQUIRED (escalate to human reviewer)')
                }
                default {
                    $errors.Add("Invalid semantic_verdict: '$verdict'")
                }
            }

            # B5. Unresolved human reviews block DEPLOY
            $reqHuman = @(Get-Prop $rec 'required_human_review' | Where-Object { $_ })
            if ($kind -eq 'DEPLOY' -and $reqHuman.Count -gt 0) {
                $errors.Add("DEPLOY blocked by unresolved required_human_review items: $($reqHuman -join '; ')")
            }
        }
    }
}

if ($errors.Count -gt 0) {
    Write-Output "SEMANTIC FAIL | lane=$laneId | kind=$kind | mode=$mode"
    foreach ($e in ($errors | Select-Object -Unique)) { Write-Output " - $e" }
    exit 1
}

$shortSha = $briefSha.Substring(0, 8)
Write-Output "SEMANTIC OK | lane=$laneId | kind=$kind | sha256=$shortSha | mode=$mode"
exit 0
