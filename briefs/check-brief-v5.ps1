<#
.SYNOPSIS
    Validates a filled DELEGATION BRIEF v5 against its STAGE receipt and compiles a stripped worker-ready brief.

.DESCRIPTION
    v4 checks (logic copied from check-brief-v4.ps1; header regex is v5):
      strip author/template HTML comments; header + KIND; prune inactive Section 4 rows; exactly ONE Kind
      block in Section 5 matching the header; zero {{...}} placeholders; sections 0, 0b, 1..6; Xel's verbatim
      invariants; INJECTION?: trust rule; redaction clause; Rule I1; "Requested by" timestamp.
    v5 checks (proposal 4.6 + V5-ROLLOUT-SPEC.md):
      1. <Ops>\lanes\<LANE>\STAGE.json exists; its base equals the brief <BASE>; its owned list equals the
         brief's owned list (normalized, compared as sets; every -Owned "..." argument in the brief too);
         ENV.md / env.json / MACHINE fingerprint / STAGE.md unchanged since staging, else "CANON FAIL: restage".
      2. The brief's env_version equals maps\<project>\env.json (and the ENV.md header).
      3. The brief's exec shell equals MACHINE.json agents.<agent>.shell, and its SHELL-<id>.md equals shell_id.
      4. Section 5 links SHELL-<id>.md and carries no v4 shell-discipline paragraph.
      5. Kind DEPLOY only with a "Deploy allowed: yes (Xel, YYYY-MM-DD HH:mm)" line.
      6. The brief's STAGE_SHA8 equals the first 8 hex chars of sha256(<LANE>\STAGE.md).
    Emits <name>.worker.md (unless -NoEmit) stamped "> Issued: <time> Europe/Sofia (CANON OK)" under the header.
    When it would emit (default or -EmitWorkerPath), it refuses an input that is already an emitted worker brief (file name
    *.worker.md or this gate's "> Issued: ... (CANON OK)" stamp): gate the source .md. -NoEmit keeps the plain content check.
    Each distinct reason prints once.
    Runs under Windows PowerShell 5.1 and pwsh 7. ASCII only.
#>
param(
    [Parameter(Mandatory = $true, Position = 0)][string]$BriefPath,
    [string]$EmitWorkerPath = '',
    [switch]$NoEmit,
    [string]$Ops = 'C:\Users\ochak\agentops'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Get-Prop {
    # Safe nested property read under StrictMode; returns $null when any part is missing. Arrays stay arrays.
    param($Obj, [string]$Path)
    $cur = $Obj
    foreach ($part in $Path.Split('.')) {
        if ($null -eq $cur) { return $null }
        if ($cur -is [string]) { return $null }
        $p = $cur.PSObject.Properties[$part]
        if ($null -eq $p) { return $null }
        $cur = $p.Value
    }
    return ,$cur
}

function Get-Sha256Hex {
    param([string]$Path)
    $raw = [System.IO.File]::ReadAllBytes($Path)
    $ms = New-Object System.IO.MemoryStream($raw.Length)
    try {
        for ($i = 0; $i -lt $raw.Length; $i++) {
            if ($raw[$i] -eq 13 -and ($i + 1) -lt $raw.Length -and $raw[$i + 1] -eq 10) { continue }
            $ms.WriteByte($raw[$i])
        }
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            $hash = $sha.ComputeHash($ms.ToArray())
        } finally {
            $sha.Dispose()
        }
    } finally {
        $ms.Dispose()
    }
    return ([System.BitConverter]::ToString($hash).Replace('-', '').ToLowerInvariant())
}

function Read-JsonFile {
    param([string]$Path)
    $txt = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    return ($txt | ConvertFrom-Json)
}

function ConvertTo-OwnedSet {
    # Normalize: split on commas, trim, strip backticks, forward slashes, lower case, drop leading ./ ; unique + sorted.
    param($Items)
    $list = New-Object 'System.Collections.Generic.List[string]'
    foreach ($it in @($Items)) {
        if ($null -eq $it) { continue }
        foreach ($piece in ([string]$it).Split(',')) {
            $n = $piece.Trim().Trim('`').Trim().Replace('\', '/').ToLowerInvariant()
            while ($n.StartsWith('./')) { $n = $n.Substring(2) }
            if ($n -and -not $list.Contains($n)) { $list.Add($n) }
        }
    }
    $arr = $list.ToArray()
    [System.Array]::Sort($arr, [System.StringComparer]::Ordinal)
    return ,$arr
}

function Get-Section {
    # Text of "## <Num>. ..." up to the next "## <x>. " heading.
    param([string]$Text, [string]$Num)
    $m = [regex]::Match($Text, '(?ms)^## ' + [regex]::Escape($Num) + '\. .*?(?=^## \S+\. |\z)')
    if ($m.Success) { return $m.Value }
    return ''
}

function Get-Short {
    param([string]$Hex)
    if (-not $Hex) { return '<none>' }
    if ($Hex.Length -gt 8) { return $Hex.Substring(0, 8) }
    return $Hex
}

if (-not (Test-Path -LiteralPath $BriefPath)) {
    Write-Output "CANON FAIL: file not found: $BriefPath"
    exit 1
}

$raw = [System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $BriefPath).Path, [System.Text.Encoding]::UTF8)
$errors = New-Object 'System.Collections.Generic.List[string]'
$restageWhy = New-Object 'System.Collections.Generic.List[string]'

# ======================= v4 checks (copied logic) =======================

# 1. Strip HTML author/template comments
$clean = [regex]::Replace($raw, '(?s)<!--.*?-->\r?\n?', '')
$clean = $clean.TrimStart("`r", "`n")

# 1b (2026-12-13, Xel): never emit from an emitted worker brief (same rule as check-brief-v4.ps1 1b). Measured: re-gating
# a worker wrote <name>.worker.worker.md and replaced its Issued time. Known by file name or by this gate's own stamp line.
# -NoEmit (content check only) is left as it was.
if (-not $NoEmit) {
    $inName = [System.IO.Path]::GetFileName((Resolve-Path -LiteralPath $BriefPath).Path)
    $workerSuffix = '.worker.md'
    $workerWhy = New-Object 'System.Collections.Generic.List[string]'
    if ($inName.EndsWith($workerSuffix, [System.StringComparison]::OrdinalIgnoreCase)) { $workerWhy.Add("its name ends in $workerSuffix") }
    if ($clean -cmatch '(?m)^> Issued: [^\r\n]*\(CANON OK\)') { $workerWhy.Add("it carries the '> Issued: ... (CANON OK)' stamp") }
    if ($clean -cmatch '(?m)^# AGENTOPS WORKER v5\.1') { $workerWhy.Add("it carries the v5.1 warm prefix header") }
    if ($workerWhy.Count -gt 0) {
        $srcName = $inName
        while ($srcName.EndsWith($workerSuffix, [System.StringComparison]::OrdinalIgnoreCase)) { $srcName = $srcName.Substring(0, $srcName.Length - $workerSuffix.Length) + '.md' }
        $srcHint = 'the authored brief, without the Issued line'
        if ($srcName -ne $inName) { $srcHint = "by name: $srcName" }
        $errors.Add("Input is an emitted worker brief ($($workerWhy -join ' and ')): gate its source .md instead ($srcHint); re-gating a worker writes a worker of a worker and overwrites its Issued time")
    }
}

# 2. Validate header and extract LANE + KIND
$allKinds = @('FIX', 'REVIEW', 'DESIGN', 'RESEARCH', 'DEPLOY')
$headerMatch = [regex]::Match($clean, '(?m)^# BRIEF v5 \| ([^|\r\n]+) \| turn (\d+) \| (FIX|REVIEW|DESIGN|RESEARCH|DEPLOY)\s*$')
if (-not $headerMatch.Success) {
    $errors.Add('Header must match: # BRIEF v5 | <LANE_ID> | turn <N> | <FIX|REVIEW|DESIGN|RESEARCH|DEPLOY>')
    $activeKind = ''
    $laneId = ''
} else {
    $activeKind = $headerMatch.Groups[3].Value.ToUpperInvariant()
    $laneId = $headerMatch.Groups[1].Value.Trim()
}

# 3. Auto-prune Section 4 skill rows that do not match active KIND
if ($activeKind) {
    $lines = New-Object 'System.Collections.Generic.List[string]'
    $inSec4 = $false
    foreach ($line in ($clean -split "`r?`n")) {
        if ($line -match '^## 4\. ') { $inSec4 = $true }
        elseif ($line -match '^## [0-9]+[a-z]?\. ') { $inSec4 = $false }

        if ($inSec4) {
            $skip = $false
            foreach ($k in $allKinds) {
                if ($k -ne $activeKind -and $line -match "^-\s+$k\s*:") {
                    $skip = $true
                    break
                }
            }
            if ($skip) { continue }
            if ($line -match '^-\s+Project:\s*(none|n/a|-)\s*$') { continue }
        }
        $lines.Add($line)
    }
    $clean = ($lines -join "`r`n") + "`r`n"
}

# 4. Verify exactly ONE Kind block exists in Section 5 and matches active KIND
$kindBlockMatches = [regex]::Matches($clean, '(?m)^-\s+\*\*(FIX|REVIEW|DESIGN|RESEARCH|DEPLOY):?\*\*')
$foundKinds = @($kindBlockMatches | ForEach-Object { $_.Groups[1].Value.ToUpperInvariant() })
if ($foundKinds.Count -ne 1) {
    $errors.Add("Section 5 must contain exactly ONE Kind block; found $($foundKinds.Count) ($($foundKinds -join ', '))")
} elseif ($activeKind -and $foundKinds[0] -ne $activeKind) {
    $errors.Add("Header KIND ($activeKind) does not match Section 5 Kind block ($($foundKinds[0]))")
}

# 5. Verify zero unfilled {{...}} placeholders remain
$placeholders = [regex]::Matches($clean, '\{\{[^}]+\}\}')
if ($placeholders.Count -gt 0) {
    $unique = @($placeholders | ForEach-Object { $_.Value } | Select-Object -Unique)
    $errors.Add("Unfilled placeholders ($($unique.Count)): $($unique -join ', ')")
}

# 6. Verify required sections 0, 0b, 1..6
foreach ($sec in @('## 0.', '## 0b.', '## 1.', '## 2.', '## 3.', '## 4.', '## 5.', '## 6.')) {
    if ($clean -notmatch "(?m)^$([regex]::Escape($sec))") {
        $errors.Add("Missing required section: $sec")
    }
}

# 7. Verify Xel's verbatim invariants were not altered
$invariants = @(
    'never change an existing test to make it pass.',
    'for a software engineer perfection means it improves the system rather than regress it.'
)
foreach ($inv in $invariants) {
    if ($clean.IndexOf($inv, [System.StringComparison]::Ordinal) -lt 0) {
        $errors.Add("Verbatim invariant missing or altered: `"$inv`"")
    }
}

# 8. Verify core safety clauses & Rule I1 compliance
if ($clean.IndexOf('INJECTION?:', [System.StringComparison]::Ordinal) -lt 0) {
    $errors.Add('Missing prompt-injection trust guard (INJECTION?: clause)')
}
if ($clean -notmatch '(?i)\bredact\b') {
    $errors.Add('Missing secret-redaction clause')
}
if ($clean -match '(?i)classify any failures.*pre-existing') {
    $errors.Add('Rule I1 violation: brief must not tell worker to dismiss/sort failures as pre-existing (use Rule I2 verdicts)')
}

# 9. Verify the brief carries a full local timestamp
if ($clean -notmatch '(?m)^- \*\*Requested by:\*\*[^\r\n]*\b\d{4}-\d{2}-\d{2} \d{2}:\d{2}\b[^\r\n]*Europe/Sofia') {
    $errors.Add('Missing timestamp: "Requested by" line must carry YYYY-MM-DD HH:mm Europe/Sofia (date-only is not enough)')
}

# ======================= v5 checks =======================

$sec0b = Get-Section $clean '0b'
$sec2 = Get-Section $clean '2'
$sec5 = Get-Section $clean '5'

# --- parse the brief's own values ---
$briefSha8 = ''
$briefProject = ''
$briefEnvVersion = ''
$stagedLine = [regex]::Match($sec0b, '(?m)^- \*\*Staged by:\*\*[^\r\n]*')
if (-not $stagedLine.Success) {
    $errors.Add('Section 0b: missing "- **Staged by:**" line')
} else {
    $m = [regex]::Match($stagedLine.Value, '\(sha256 ([^)\s]*)\)')
    if ($m.Success -and $m.Groups[1].Value -match '^[0-9A-Fa-f]{8}$') { $briefSha8 = $m.Groups[1].Value.ToLowerInvariant() }
    else { $errors.Add('Section 0b: STAGE_SHA8 must be "(sha256 <8 hex chars>)" on the Staged by line') }

    $m = [regex]::Match($stagedLine.Value, 'maps\\([^\\`\s]+)\\ENV\.md')
    if ($m.Success -and $m.Groups[1].Value -match '^[A-Za-z0-9._-]+$') { $briefProject = $m.Groups[1].Value }
    else { $errors.Add('Section 0b: cannot read PROJECT from "maps\<project>\ENV.md" (letters, digits, . _ - only)') }

    $m = [regex]::Match($stagedLine.Value, 'env_version\s+([^\s.,;]+)')
    if ($m.Success -and $m.Groups[1].Value -match '^\d+$') { $briefEnvVersion = $m.Groups[1].Value }
    else { $errors.Add('Section 0b: env_version must be a whole number on the Staged by line') }
}

$briefShell = ''
$briefShellId0b = ''
$shellLine = [regex]::Match($sec0b, '(?m)^- \*\*Your exec shell:\*\*\s*(.+?)\s*\(from MACHINE\.json\)[^\r\n]*')
if (-not $shellLine.Success) {
    $errors.Add('Section 0b: missing "- **Your exec shell:** <shell> (from MACHINE.json)" line')
} else {
    $briefShell = $shellLine.Groups[1].Value.Trim().Trim('`').Trim()
    $m = [regex]::Match($shellLine.Value, 'SHELL-([A-Za-z0-9]+)\.md')
    if ($m.Success) { $briefShellId0b = $m.Groups[1].Value }
    else { $errors.Add('Section 0b: exec shell line must link <OPS>\briefs\SHELL-<id>.md') }
}

$agentText = ''
$idLine = [regex]::Match($clean, '(?m)^- \*\*Identity:\*\*\s*([^\r\n]*)')
if ($idLine.Success) {
    $agentText = $idLine.Groups[1].Value
    $cut = $agentText.IndexOf('(')
    if ($cut -lt 0) { $cut = $agentText.IndexOf('Wrong model') }
    if ($cut -ge 0) { $agentText = $agentText.Substring(0, $cut) }
    $agentText = $agentText.Trim().TrimEnd('.').Trim()
}
if (-not $agentText) { $errors.Add('Section 0: cannot read the agent name from the "- **Identity:**" line') }

$briefBase = ''
$m = [regex]::Match($clean, '<BASE>=([^`\s)|]+)')
if ($m.Success -and $m.Groups[1].Value -match '^[0-9A-Fa-f]{7,40}$') { $briefBase = $m.Groups[1].Value.ToLowerInvariant() }
else { $errors.Add('Section 0: <BASE>= must be a commit sha (7-40 hex chars)') }

$briefOwned = $null
$m = [regex]::Match($sec2, '(?m)^- \*\*Write \(you own\):\*\*\s*`([^`]*)`')
if ($m.Success) { $briefOwned = ConvertTo-OwnedSet $m.Groups[1].Value }
else { $errors.Add('Section 2: "- **Write (you own):**" must start with the owned list in backticks (STAGE.json owned, comma-separated)') }

if ($null -ne $briefOwned) {
    $briefOwnedKey = [string]::Join(',', $briefOwned)
    foreach ($om in [regex]::Matches($clean, '-Owned "([^"]*)"')) {
        $argSet = ConvertTo-OwnedSet $om.Groups[1].Value
        if ([string]::Join(',', $argSet) -ne $briefOwnedKey) {
            $errors.Add("Owned mismatch inside the brief: -Owned `"$($om.Groups[1].Value)`" differs from the Section 2 Write list")
        }
    }
}

# --- ops root and lane id ---
$opsOk = Test-Path -LiteralPath $Ops -PathType Container
if (-not $opsOk) { $errors.Add("Ops root not found: $Ops") }
if ($laneId -and $laneId -notmatch '^[A-Za-z0-9._-]+$') {
    $errors.Add("LANE_ID '$laneId' may hold only letters, digits, . _ -")
    $laneId = ''
}

# --- load MACHINE.json ---
$machine = $null
$machinePath = Join-Path $Ops 'machine\MACHINE.json'
if ($opsOk) {
    if (-not (Test-Path -LiteralPath $machinePath -PathType Leaf)) {
        $errors.Add("MACHINE missing: $machinePath (run scripts\lane-machine.ps1)")
    } else {
        try { $machine = Read-JsonFile $machinePath } catch { $errors.Add("MACHINE.json unreadable: $($_.Exception.Message)") }
    }
}

# --- load project profile ---
$envObj = $null
$envMdPath = ''
$envJsonPath = ''
$envMdVersion = ''
if ($opsOk -and $briefProject) {
    $envMdPath = Join-Path $Ops "maps\$briefProject\ENV.md"
    $envJsonPath = Join-Path $Ops "maps\$briefProject\env.json"
    if (-not (Test-Path -LiteralPath $envMdPath -PathType Leaf)) { $errors.Add("ENV.md missing: $envMdPath"); $envMdPath = '' }
    else {
        $firstLine = ([System.IO.File]::ReadAllText($envMdPath, [System.Text.Encoding]::UTF8) -split "`r?`n")[0]
        $hm = [regex]::Match($firstLine, '^\s*# ENV\b.*?env_version:\s*(\d+)')
        if ($hm.Success) { $envMdVersion = $hm.Groups[1].Value }
        else { $errors.Add("ENV.md first line carries no 'env_version: <n>': $envMdPath") }
    }
    if (-not (Test-Path -LiteralPath $envJsonPath -PathType Leaf)) { $errors.Add("env.json missing: $envJsonPath"); $envJsonPath = '' }
    else {
        try { $envObj = Read-JsonFile $envJsonPath } catch { $errors.Add("env.json unreadable: $($_.Exception.Message)") }
    }
}

# --- check 2: env_version ---
if ($null -ne $envObj) {
    if ([string](Get-Prop $envObj 'schema') -ne 'agentops-env/1') { $errors.Add("env.json schema is not agentops-env/1: $envJsonPath") }
    $envJsonVersion = [string](Get-Prop $envObj 'env_version')
    if ($envMdVersion -and $envJsonVersion -ne $envMdVersion) {
        $errors.Add("Profile inconsistent: ENV.md env_version $envMdVersion != env.json env_version $envJsonVersion (bump both together)")
    }
    if ($briefEnvVersion -and $briefEnvVersion -ne $envJsonVersion) {
        $errors.Add("env_version mismatch: brief says $briefEnvVersion, profile maps\$briefProject\env.json says $envJsonVersion")
    }
}

# --- check 1 + 6: STAGE receipt ---
$stage = $null
if ($opsOk -and $laneId) {
    $laneDir = Join-Path $Ops "lanes\$laneId"
    $stagePath = Join-Path $laneDir 'STAGE.json'
    $stageMdPath = Join-Path $laneDir 'STAGE.md'
    if (-not (Test-Path -LiteralPath $stagePath -PathType Leaf)) {
        $errors.Add("STAGE missing: $stagePath (Jarvis runs scripts\lane-stage.ps1 before dispatch)")
    } else {
        try { $stage = Read-JsonFile $stagePath } catch { $errors.Add("STAGE.json unreadable: $($_.Exception.Message)") }
    }

    $stageMdSha = ''
    if (-not (Test-Path -LiteralPath $stageMdPath -PathType Leaf)) {
        $errors.Add("STAGE.md missing: $stageMdPath")
    } else {
        $stageMdSha = Get-Sha256Hex $stageMdPath
        if ($briefSha8 -and $stageMdSha.Substring(0, 8) -ne $briefSha8) {
            $errors.Add("STAGE_SHA8 mismatch: brief says $briefSha8, sha256(STAGE.md) starts $($stageMdSha.Substring(0, 8)) (refill Section 0b from the current STAGE.md)")
        }
    }

    if ($null -ne $stage) {
        if ([string](Get-Prop $stage 'schema') -ne 'agentops-stage/1') { $errors.Add("STAGE.json schema is not agentops-stage/1: $stagePath") }
        $sLane = [string](Get-Prop $stage 'lane')
        if ($sLane -ne $laneId) { $errors.Add("STAGE.json lane '$sLane' != brief lane '$laneId'") }
        $sProject = [string](Get-Prop $stage 'project')
        if ($briefProject -and $sProject -ne $briefProject) { $errors.Add("STAGE.json project '$sProject' != brief project '$briefProject'") }

        # base
        $sBase = ([string](Get-Prop $stage 'base')).ToLowerInvariant()
        if ($sBase -notmatch '^[0-9a-f]{7,40}$') { $errors.Add("STAGE.json base is not a sha: '$sBase'") }
        elseif ($briefBase -and -not $sBase.StartsWith($briefBase, [System.StringComparison]::Ordinal)) {
            $errors.Add("Base mismatch: brief <BASE>=$briefBase, STAGE.json base=$sBase")
        }

        # owned (sets)
        $sOwnedRaw = Get-Prop $stage 'owned'
        if ($null -eq $sOwnedRaw) { $errors.Add('STAGE.json has no owned list') }
        elseif ($null -ne $briefOwned) {
            $sOwned = ConvertTo-OwnedSet $sOwnedRaw
            $onlyBrief = @($briefOwned | Where-Object { $sOwned -notcontains $_ })
            $onlyStage = @($sOwned | Where-Object { $briefOwned -notcontains $_ })
            if ($onlyBrief.Count -gt 0 -or $onlyStage.Count -gt 0) {
                $errors.Add("Owned mismatch: brief Write list vs STAGE.json owned; only in brief: [$($onlyBrief -join ', ')]; only in STAGE: [$($onlyStage -join ', ')]")
            }
        }

        # profile drift -> restage
        $sEnvSha = [string](Get-Prop $stage 'env.env_sha256')
        if (-not $sEnvSha) { $errors.Add('STAGE.json lacks env.env_sha256') }
        elseif ($envMdPath) {
            $nowSha = Get-Sha256Hex $envMdPath
            if ($nowSha -ne $sEnvSha.ToLowerInvariant()) { $restageWhy.Add("ENV.md changed after staging: sha256 now $(Get-Short $nowSha), staged $(Get-Short $sEnvSha.ToLowerInvariant())") }
        }
        $sEnvJsonSha = [string](Get-Prop $stage 'env.envjson_sha256')
        if ($sEnvJsonSha -and $envJsonPath) {
            $nowSha = Get-Sha256Hex $envJsonPath
            if ($nowSha -ne $sEnvJsonSha.ToLowerInvariant()) { $restageWhy.Add("env.json changed after staging: sha256 now $(Get-Short $nowSha), staged $(Get-Short $sEnvJsonSha.ToLowerInvariant())") }
        }
        $sEnvVer = [string](Get-Prop $stage 'env.env_version')
        if ($sEnvVer -and $null -ne $envObj -and $sEnvVer -ne [string](Get-Prop $envObj 'env_version')) {
            $restageWhy.Add("env_version changed after staging: staged $sEnvVer, profile now $([string](Get-Prop $envObj 'env_version'))")
        }
        $sFp = [string](Get-Prop $stage 'machine.fingerprint')
        $mFp = ''
        if ($null -ne $machine) { $mFp = [string](Get-Prop $machine 'fingerprint.sha256') }
        if ($sFp -and $mFp -and $sFp.ToLowerInvariant() -ne $mFp.ToLowerInvariant()) {
            $restageWhy.Add("MACHINE.json re-measured with a new fingerprint after staging: now $(Get-Short $mFp.ToLowerInvariant()), staged $(Get-Short $sFp.ToLowerInvariant())")
        }
        $sMdSha = [string](Get-Prop $stage 'stage_md_sha256')
        if ($sMdSha -and $stageMdSha -and $sMdSha.ToLowerInvariant() -ne $stageMdSha) {
            $restageWhy.Add("STAGE.md changed after staging: sha256 now $(Get-Short $stageMdSha), STAGE.json says $(Get-Short $sMdSha.ToLowerInvariant())")
        }
    }
}

# --- check 3: exec shell matches MACHINE.json for the agent ---
if ($null -ne $machine -and $agentText) {
    $agents = Get-Prop $machine 'agents'
    $bestKey = ''
    $bestLen = 0
    $tie = $false
    if ($null -ne $agents) {
        foreach ($ap in $agents.PSObject.Properties) {
            $agentNames = Get-Prop $ap.Value 'names'   # assignment keeps the array as-is; @() would nest it
            foreach ($nm in $agentNames) {
                $n = [string]$nm
                if (-not $n) { continue }
                if ($agentText.IndexOf($n, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                    if ($n.Length -gt $bestLen) { $bestKey = $ap.Name; $bestLen = $n.Length; $tie = $false }
                    elseif ($n.Length -eq $bestLen -and $ap.Name -ne $bestKey) { $tie = $true }
                }
            }
        }
    }
    if (-not $bestKey) {
        $errors.Add("Agent '$agentText' matches no MACHINE.json agents[*].names")
    } elseif ($tie) {
        $errors.Add("Agent '$agentText' matches names of more than one MACHINE.json agent")
    } else {
        $agentObj = Get-Prop $agents $bestKey
        $mShell = [string](Get-Prop $agentObj 'shell')
        $mShellId = [string](Get-Prop $agentObj 'shell_id')
        if ($briefShell -and $briefShell -ne $mShell) {
            $errors.Add("Exec shell mismatch: brief says '$briefShell', MACHINE.json agents.$bestKey.shell says '$mShell'")
        }
        if ($briefShellId0b -and $briefShellId0b -ne $mShellId) {
            $errors.Add("Section 0b links SHELL-$briefShellId0b.md, MACHINE.json agents.$bestKey.shell_id is '$mShellId'")
        }
        foreach ($sm in [regex]::Matches($sec5, 'SHELL-([A-Za-z0-9]+)\.md')) {
            if ($sm.Groups[1].Value -ne $mShellId) {
                $errors.Add("Section 5 links SHELL-$($sm.Groups[1].Value).md, MACHINE.json agents.$bestKey.shell_id is '$mShellId'")
            }
        }
        if ($mShellId -and -not (Test-Path -LiteralPath (Join-Path $PSScriptRoot "SHELL-$mShellId.md") -PathType Leaf)) {
            $errors.Add("Shell recipe file missing next to this checker: SHELL-$mShellId.md")
        }
    }
}

# --- check 4: no v4 shell paragraph in Section 5; one SHELL-*.md link ---
if ($sec5) {
    $v4Markers = @('**Shell discipline', '$PSVersionTable.PSVersion', 'PowerShell syntax only', 'Never nest PowerShell inside cmd quotes', 'Never assign PowerShell automatic variables', 'Bash eats')
    foreach ($mk in $v4Markers) {
        if ($sec5.IndexOf($mk, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
            $errors.Add("Section 5 still carries the v4 shell paragraph (found '$mk'); replace it with the one-line SHELL-<id>.md link")
            break
        }
    }
    if ($sec5 -notmatch 'SHELL-[A-Za-z0-9]+\.md') {
        $errors.Add('Section 5 must link <OPS>\briefs\SHELL-<id>.md')
    }
}

# --- check 5: DEPLOY only when explicitly allowed ---
if ($activeKind -eq 'DEPLOY') {
    if ($clean -notmatch '(?m)^\s*(?:-\s+)?(?:\*\*)?Deploy allowed:(?:\*\*)?\s+yes \(Xel, \d{4}-\d{2}-\d{2} \d{2}:\d{2}\)\s*$') {
        $errors.Add('Kind DEPLOY needs the line "Deploy allowed: yes (Xel, YYYY-MM-DD HH:mm)"')
    }
}

# ======================= verdict =======================
if ($errors.Count -gt 0 -or $restageWhy.Count -gt 0) {
    # Each distinct reason once, first-seen order: checks that walk repeated occurrences add the same text per occurrence
    # (measured 2026-12-13: one Section 2 Write-list edit printed the inside-brief owned line once per -Owned command, 3x).
    $printed = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    Write-Output 'CANON FAIL'
    if ($restageWhy.Count -gt 0) {
        Write-Output ' - CANON FAIL: restage'
        foreach ($w in $restageWhy) { if ($printed.Add("why: $w")) { Write-Output "   why: $w" } }
    }
    foreach ($e in $errors) { if ($printed.Add($e)) { Write-Output " - $e" } }
    exit 1
}

if (-not $NoEmit) {
    if (-not $EmitWorkerPath) {
        $fullIn = (Resolve-Path -LiteralPath $BriefPath).Path
        $dir = Split-Path -Parent $fullIn
        $base = [System.IO.Path]::GetFileNameWithoutExtension($fullIn)
        $EmitWorkerPath = Join-Path $dir "$base.worker.md"
    }
    # Stamp the issue time right under the header. An input carrying this gate's stamp never gets here (1b refuses it);
    # this drops any other '> Issued:' line so the worker carries exactly one stamp.
    $sofiaNow = [System.TimeZoneInfo]::ConvertTimeBySystemTimeZoneId([DateTime]::UtcNow, 'FLE Standard Time')
    $issued = $sofiaNow.ToString('yyyy-MM-dd HH:mm')
    $clean = [regex]::Replace($clean, '(?m)^> Issued: [^\r\n]*\r?\n', '')
    $hdrRx = New-Object System.Text.RegularExpressions.Regex('(?m)^(# BRIEF v5[^\r\n]*\r?\n)')
    $clean = $hdrRx.Replace($clean, ('${1}' + "> Issued: $issued Europe/Sofia (CANON OK)`r`n"), 1)
    # v5.1 Warm-Prefix injection: prepend byte-identical static digest at byte 0 for cross-worker LLM prefix caching
    $prefixPath = Join-Path $PSScriptRoot 'WORKER-PREFIX-v5.md'
    $prefixTag = 'prefix=none'
    if (Test-Path -LiteralPath $prefixPath -PathType Leaf) {
        $prefixText = [System.IO.File]::ReadAllText($prefixPath, [System.Text.Encoding]::UTF8).TrimEnd("`r", "`n")
        $m2Issues = New-Object 'System.Collections.Generic.List[string]'
        if ([regex]::IsMatch($prefixText, '(?i)[A-Z]:\\(?:lab|Users)\\')) { $m2Issues.Add('hardcoded host/project path (C:\lab\ or C:\Users\)') }
        if ([regex]::IsMatch($prefixText, '\b20\d{2}-\d{2}-\d{2}\b')) { $m2Issues.Add('hardcoded ISO date (YYYY-MM-DD)') }
        if ([regex]::IsMatch($prefixText, '\{\{[A-Z0-9_]+\}\}')) { $m2Issues.Add('unfilled template placeholder ({{...}})') }
        if ([regex]::IsMatch($prefixText, '\b(?:REQ-\d+|AC\d+)\b')) { $m2Issues.Add('turn deliverable ID (REQ-N / ACN)') }
        if ([regex]::IsMatch($prefixText, '(?i)\bui-smoke\.mjs\b')) { $m2Issues.Add('single-stack script reference (ui-smoke.mjs)') }
        if ($m2Issues.Count -gt 0) {
            Write-Output 'CANON FAIL'
            Write-Output (" - Rule M2 prefix hygiene violation in WORKER-PREFIX-v5.md: $($m2Issues -join '; ')")
            exit 1
        }
        $clean = $prefixText + "`r`n`r`n" + $clean
        $prefixTag = "prefix=v5.1($($prefixText.Length)B)"
    }
    [System.IO.File]::WriteAllText($EmitWorkerPath, $clean, $utf8NoBom)
    $savedBytes = $raw.Length - $clean.Length
    Write-Output "CANON OK | kind=$activeKind | issued=$issued Europe/Sofia | worker=$EmitWorkerPath | $prefixTag | delta=${savedBytes}B"
} else {
    Write-Output "CANON OK | kind=$activeKind | no-emit"
}
exit 0
