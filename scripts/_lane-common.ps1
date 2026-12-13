Set-StrictMode -Version Latest

$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Get-LocalHHMM {
    return (Get-Date -Format 'HH:mm')
}

function Write-ProgressLine {
    param(
        [Parameter(Mandatory)][string]$LaneDir,
        [Parameter(Mandatory)][string]$LaneId,
        [Parameter(Mandatory)][string]$Message
    )
    $log = Join-Path $LaneDir 'PROGRESS.log'
    $line = "[$LaneId] $(Get-LocalHHMM) $Message"
    [System.IO.File]::AppendAllText($log, "$line`r`n", $script:Utf8NoBom)
}

function Expand-PathList {
    param([string[]]$Items = @())
    $out = New-Object 'System.Collections.Generic.List[string]'
    foreach ($it in $Items) {
        if (-not $it) { continue }
        # Handles PowerShell -File flattening array args into a single comma-separated string
        foreach ($part in ($it -split ',')) {
            $t = $part.Trim().Trim('"').Trim("'")
            if ($t -and $t -ne 'none') { $out.Add($t) }
        }
    }
    return @($out)
}

# Split a string on a single-character delimiter, ignoring delimiters inside double quotes.
function Split-OutsideQuotes {
    param([string]$Text, [char]$Delimiter)
    $parts = New-Object 'System.Collections.Generic.List[string]'
    $sb = New-Object System.Text.StringBuilder
    $inQ = $false
    foreach ($ch in $Text.ToCharArray()) {
        if ($ch -eq '"') { $inQ = -not $inQ; [void]$sb.Append($ch); continue }
        if ($ch -eq $Delimiter -and -not $inQ) { $parts.Add($sb.ToString()); [void]$sb.Clear(); continue }
        [void]$sb.Append($ch)
    }
    $parts.Add($sb.ToString())
    return @($parts)
}

# Command list splitting (v5, proposal 4.4 lane-verify row). Accepts:
#   - an array of commands (2+ elements): each element is one command (';;' inside an element still splits, as in v4);
#   - one string with ';;' -> split on ';;' (v4 behaviour, wins when present);
#   - one string with ';' and no ';;' -> split on ';' outside double quotes.
# Returns Mode (';;' | ';' | 'array' | 'single' | 'none') and Items.
function Split-CommandList {
    param([string[]]$Items = @())
    $out = New-Object 'System.Collections.Generic.List[string]'
    $given = @($Items | Where-Object { $_ })
    $modes = New-Object 'System.Collections.Generic.List[string]'
    foreach ($it in $given) {
        if ($it.Contains(';;')) {
            $parts = @($it -split ';;'); $m = ';;'
        } elseif ($given.Count -eq 1 -and $it.Contains(';')) {
            $parts = @(Split-OutsideQuotes -Text $it -Delimiter ';'); $m = ';'
        } else {
            $parts = @($it); $m = if ($given.Count -gt 1) { 'array' } else { 'single' }
        }
        if (-not $modes.Contains($m)) { $modes.Add($m) }
        foreach ($part in $parts) {
            $t = $part.Trim()
            if ($t -and $t -ne 'none') { $out.Add($t) }
        }
    }
    $mode = if ($modes.Count -eq 0) { 'none' } else { ($modes -join '+') }
    return [pscustomobject]@{ Mode = $mode; Items = @($out) }
}

function Expand-CommandList {
    param([string[]]$Items = @())
    return @((Split-CommandList -Items $Items).Items)
}

function Invoke-HiddenProcess {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter(Mandatory)][string]$Arguments,
        [Parameter(Mandatory)][string]$WorkingDirectory,
        [hashtable]$EnvOverrides = @{},
        [string]$HeartbeatLaneDir = '',
        [string]$HeartbeatLaneId = '',
        [string]$HeartbeatLabel = '',
        [int]$HeartbeatIntervalSec = 240
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = $Arguments
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true

    foreach ($k in $EnvOverrides.Keys) {
        $psi.EnvironmentVariables[$k] = [string]$EnvOverrides[$k]
    }

    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    [void]$p.Start()

    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()

    if ($HeartbeatLaneDir -and $HeartbeatLaneId -and $HeartbeatIntervalSec -gt 0) {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $waitMs = $HeartbeatIntervalSec * 1000
        $label = if ($HeartbeatLabel) { $HeartbeatLabel } else { $FilePath }
        while (-not $p.WaitForExit($waitMs)) {
            $elapsedSec = [int][Math]::Round($sw.Elapsed.TotalSeconds)
            # Rule E2 compliant STATE=STILL
            Write-ProgressLine -LaneDir $HeartbeatLaneDir -LaneId $HeartbeatLaneId -Message "STILL item -: running $label (${elapsedSec}s elapsed)"
        }
        $sw.Stop()
    } else {
        $p.WaitForExit()
    }

    $stdout = $outTask.GetAwaiter().GetResult()
    $stderr = $errTask.GetAwaiter().GetResult()
    $combined = $stdout
    if ($stderr) {
        if ($combined -and -not $combined.EndsWith("`n")) { $combined += "`r`n" }
        $combined += $stderr
    }

    return [pscustomobject]@{
        ExitCode = $p.ExitCode
        Output   = $combined
    }
}

function Normalize-RelPath {
    param([string]$Path)
    return ($Path.Trim().Trim('"').Replace('\', '/').TrimStart('./').TrimEnd('/').ToLowerInvariant())
}

function Get-StatusPath {
    param([string]$StatusLine)
    if ($StatusLine.Length -lt 4) { return '' }
    $raw = $StatusLine.Substring(3).Trim()
    if ($raw -match ' -> ') { $raw = ($raw -split ' -> ')[-1] }
    return (Normalize-RelPath $raw)
}

# Staging-insensitive identity of a `git status --short` line (fix 2026-12-06, review AC7):
# lane-snap stages owned files, which turns ' M'/'??' into 'M '/'A '; comparing raw lines made that look
# like a removed+added collision. Key = effective worktree state + normalized path.
# ' M','M ','MM' -> M | '??','A ','AM' -> N | ' D','D ' -> D | others keep their code.
function Get-StatusKey {
    param([string]$StatusLine)
    if ($StatusLine.Length -lt 4) { return $StatusLine }
    $x = [string]$StatusLine[0]
    $y = [string]$StatusLine[1]
    $p = Get-StatusPath $StatusLine
    if ($x -eq '?' -and $y -eq '?') { return "N $p" }
    $c = if ($y -ne ' ') { $y } else { $x }
    if ($c -eq 'A' -or ($x -eq 'A' -and $c -ne 'D')) { $c = 'N' }
    return "$c $p"
}

function Test-PathAllowed {
    param(
        [Parameter(Mandatory)][string]$NormalizedPath,
        [System.Collections.Generic.HashSet[string]]$OwnedSet,
        [string[]]$GeneratedPatterns = @()
    )
    if ($OwnedSet.Contains($NormalizedPath)) { return $true }
    # Owned folder entries (fix 2026-12-06 11:17): an untracked folder shows as one '?? dir/' line, but once
    # lane-snap stages it, git lists every file inside. Treat each owned entry as a folder prefix too.
    if ($OwnedSet) {
        foreach ($o in $OwnedSet) {
            if ($o -and $NormalizedPath.StartsWith("$o/")) { return $true }
        }
    }
    foreach ($rawPat in $GeneratedPatterns) {
        if (-not $rawPat) { continue }
        $pat = Normalize-RelPath $rawPat
        if ($NormalizedPath -like $pat) { return $true }
        if ($pat.EndsWith('/*')) {
            $dirPrefix = $pat.Substring(0, $pat.Length - 2)
            if ($NormalizedPath -eq $dirPrefix -or $NormalizedPath.StartsWith("$dirPrefix/")) {
                return $true
            }
        }
    }
    return $false
}

function Assert-NoCollision {
    param(
        [Parameter(Mandatory)][string]$LaneDir,
        [Parameter(Mandatory)][string]$LaneId,
        [Parameter(Mandatory)][string]$WorkDir,
        [string[]]$Owned = @(),
        [string[]]$AllowedGenerated = @()
    )
    $ownedList = Expand-PathList $Owned
    $genList   = Expand-PathList $AllowedGenerated

    $s0Path = Join-Path $LaneDir 'out\S0.txt'
    $s0Lines = @()
    if (Test-Path $s0Path) {
        $s0Lines = @(Get-Content -Path $s0Path | Where-Object { $_ -ne '' })
    }

    $s0UntrackedDirs = New-Object 'System.Collections.Generic.List[string]'
    foreach ($l in $s0Lines) {
        if ($l -match '^\?\?\s+.+/$') { $s0UntrackedDirs.Add((Get-StatusPath $l)) }
    }
    $useUall = ($s0UntrackedDirs.Count -eq 0)
    $gitStArgs = if ($useUall) { 'status --short --untracked-files=all' } else { 'status --short' }
    $res = Invoke-HiddenProcess -FilePath 'git' -Arguments $gitStArgs -WorkingDirectory $WorkDir
    $nowLines = @($res.Output -split "`r?`n" | Where-Object { $_ -ne '' })

    $ownedSet = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($o in $ownedList) { [void]$ownedSet.Add((Normalize-RelPath $o)) }

    $s0Set = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($l in $s0Lines) { [void]$s0Set.Add((Get-StatusKey $l)) }

    $nowSet = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($l in $nowLines) { [void]$nowSet.Add((Get-StatusKey $l)) }

    $foreign = New-Object 'System.Collections.Generic.List[string]'
    foreach ($l in $nowLines) {
        if (-not $s0Set.Contains((Get-StatusKey $l))) {
            $p = Get-StatusPath $l
            if (-not (Test-PathAllowed -NormalizedPath $p -OwnedSet $ownedSet -GeneratedPatterns $genList)) {
                $coveredByS0Dir = $false
                if ($l -match '^\?\?\s+') {
                    foreach ($d in $s0UntrackedDirs) {
                        if ($d -and $p.StartsWith("$d/")) { $coveredByS0Dir = $true; break }
                    }
                }
                if (-not $coveredByS0Dir) { $foreign.Add("+ $l") }
            }
        }
    }
    foreach ($l in $s0Lines) {
        if (-not $nowSet.Contains((Get-StatusKey $l))) {
            $p = Get-StatusPath $l
            if (-not (Test-PathAllowed -NormalizedPath $p -OwnedSet $ownedSet -GeneratedPatterns $genList)) {
                # Untracked parent dir expansion (e.g. '?? verify/' splits when an owned path inside 'verify/...' is created/staged)
                $isExpandedParent = $false
                if ($l -match '^\?\?\s+.+/$') {
                    foreach ($o in $ownedSet) {
                        if ($o -and $o.StartsWith("$p/")) { $isExpandedParent = $true; break }
                    }
                }
                if (-not $isExpandedParent) { $foreign.Add("- $l") }
            }
        }
    }

    if ($foreign.Count -gt 0) {
        $sNowPath = Join-Path $LaneDir 'out\S-collision.txt'
        [System.IO.File]::WriteAllText($sNowPath, ($nowLines -join "`r`n") + "`r`n", $script:Utf8NoBom)
        Write-ProgressLine -LaneDir $LaneDir -LaneId $LaneId -Message 'ERROR item -: COLLISION: worktree changed'
        Write-Output 'BLOCKED: COLLISION: worktree changed'
        Write-Output "S0: $s0Path | Current: $sNowPath"
        $foreign | Select-Object -First 20 | ForEach-Object { Write-Output $_ }
        exit 3
    }

    return $nowLines
}

# Raw relative form that KEEPS leading dots (Normalize-RelPath strips them: '.devin/x' -> 'devin/x').
function ConvertTo-RawRelPath {
    param([string]$Path)
    $p = $Path.Trim().Trim('"').Trim("'").Replace('\', '/')
    while ($p.StartsWith('./')) { $p = $p.Substring(2) }
    return $p.TrimEnd('/').ToLowerInvariant()
}

# Paths that are never staged by lane scripts: '.devin/' always; for a v5 lane also STAGE.json s0.expectedForeign.
function Get-NeverStagePrefixes {
    param([string]$LaneDir = '')
    $list = New-Object 'System.Collections.Generic.List[string]'
    $list.Add('.devin')
    if ($LaneDir) {
        $st = Get-LaneStage -LaneDir $LaneDir
        if ($st.Exists -and $st.Data) {
            $s0 = Get-JsonProp $st.Data 's0'
            $ef = if ($s0) { Get-JsonProp $s0 'expectedForeign' } else { $null }
            foreach ($e in @($ef)) {
                if ($e) { $r = ConvertTo-RawRelPath ([string]$e); if ($r -and -not $list.Contains($r)) { $list.Add($r) } }
            }
        }
    }
    return @($list)
}

function Test-NeverStage {
    param([string]$Rel, [string[]]$Prefixes)
    $r = ConvertTo-RawRelPath $Rel
    foreach ($p in $Prefixes) {
        if ($r -eq $p -or $r.StartsWith("$p/")) { return $p }
    }
    return ''
}

# '' when the owned list may be staged, else the refusal reason. An empty list or an entry that names the
# whole tree ('.', '*', ':/') would behave like 'git add -A' (proposal 4.4 lane-snap row).
function Get-OwnedRefusal {
    param([string[]]$Owned = @())
    $ownedList = @(Expand-PathList $Owned)
    if ($ownedList.Count -eq 0) { return 'empty owned list' }
    foreach ($rel in $ownedList) {
        $r = ConvertTo-RawRelPath $rel
        if ($r -eq '' -or $r -eq '.' -or $r -eq '*' -or $r -eq '**' -or $r -eq ':' -or $r -eq ':/' -or $r.StartsWith(':(')) {
            return "owned entry stages the whole tree: '$rel'"
        }
    }
    return ''
}

function Invoke-StageOwnedFiles {
    param(
        [Parameter(Mandatory)][string]$WorkDir,
        [string[]]$Owned = @(),
        [string]$LaneDir = ''
    )
    $refusal = Get-OwnedRefusal -Owned $Owned
    if ($refusal) { throw "SNAP FAIL: $refusal" }
    $ownedList = Expand-PathList $Owned
    $neverStage = @(Get-NeverStagePrefixes -LaneDir $LaneDir)
    $stageArgs = New-Object 'System.Collections.Generic.List[string]'
    foreach ($rel in $ownedList) {
        $hit = Test-NeverStage -Rel $rel -Prefixes $neverStage
        if ($hit) {
            Write-Host "WARN: owned entry '$rel' is under foreign path '$hit/' and is never staged (skipped)"
            continue
        }
        $full = Join-Path $WorkDir ($rel.Replace('/', '\'))
        $exists = Test-Path -LiteralPath $full
        if (-not $exists) {
            $ls = Invoke-HiddenProcess -FilePath 'git' -Arguments "ls-files --error-unmatch -- `"$rel`"" -WorkingDirectory $WorkDir
            if ($ls.ExitCode -ne 0) { continue }
        }
        $stageArgs.Add("`"$rel`"")
    }
    if ($stageArgs.Count -gt 0) {
        $argLine = 'add -- ' + ($stageArgs -join ' ')
        $addRes = Invoke-HiddenProcess -FilePath 'git' -Arguments $argLine -WorkingDirectory $WorkDir
        if ($addRes.ExitCode -ne 0) {
            throw "git $argLine failed (exit $($addRes.ExitCode)): $($addRes.Output)"
        }
    }
    return $stageArgs.Count
}

# ---------------------------------------------------------------------------------------------
# v5 lane environment helpers (BRIEF v5 rollout, 2026-12-07). Shared by lane-test.ps1 and lane-run.ps1.
# ---------------------------------------------------------------------------------------------

# StrictMode-safe property read on ConvertFrom-Json output ($null when absent).
function Get-JsonProp {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    $pr = $Object.PSObject.Properties[$Name]
    if ($null -eq $pr) { return $null }
    return $pr.Value
}

# <LANE>\STAGE.json: Exists=$false for a v4 lane; Data=$null + Error when it exists but cannot be parsed.
function Get-LaneStage {
    param([string]$LaneDir)
    $p = Join-Path $LaneDir 'STAGE.json'
    if (-not (Test-Path -LiteralPath $p)) { return [pscustomobject]@{ Exists = $false; Path = $p; Data = $null; Error = '' } }
    try {
        $d = [IO.File]::ReadAllText($p) | ConvertFrom-Json
        return [pscustomobject]@{ Exists = $true; Path = $p; Data = $d; Error = '' }
    } catch {
        return [pscustomobject]@{ Exists = $true; Path = $p; Data = $null; Error = "$($_.Exception.Message)" }
    }
}

function Get-StagePin {
    param($StageData)
    $rt = Get-JsonProp $StageData 'runtime'
    if (-not $rt) { return '' }
    $pin = Get-JsonProp $rt 'pin'
    if ($pin) { return ([string]$pin).Trim() }
    return ''
}

function Get-FullPathSafe {
    param([string]$Path)
    if (-not $Path) { return '' }
    try { return ([IO.Path]::GetFullPath($Path.Trim().Trim('"'))).TrimEnd('\') } catch { return $Path.Trim().TrimEnd('\') }
}

# '' when NodeDir is a real install folder, else why it is the nvm shim. Sources: folder name (.nodejs / .shim),
# $env:NVM_SYMLINK and its junction target, MACHINE.json traps.nodejs_shim.path. No hardcoded machine path.
function Get-NodeShimReason {
    param([string]$NodeDir, [string]$Ops = '')
    if (-not $NodeDir -or $NodeDir -eq 'none') { return '' }
    $full = Get-FullPathSafe $NodeDir
    $leaf = Split-Path -Leaf $full
    if ($leaf -ieq '.nodejs' -or $leaf -ieq '.shim') { return "folder name '$leaf' is the nvm shim" }
    $cands = New-Object 'System.Collections.Generic.List[string]'
    if ($env:NVM_SYMLINK) { $cands.Add([string]$env:NVM_SYMLINK) }
    if ($Ops) {
        $mj = Join-Path $Ops 'machine\MACHINE.json'
        if (Test-Path -LiteralPath $mj) {
            try {
                $m = [IO.File]::ReadAllText($mj) | ConvertFrom-Json
                $traps = Get-JsonProp $m 'traps'
                $shim = if ($traps) { Get-JsonProp $traps 'nodejs_shim' } else { $null }
                $sp = if ($shim) { [string](Get-JsonProp $shim 'path') } else { '' }
                if ($sp) {
                    if ($sp -match '\.exe$') { $sp = Split-Path -Parent $sp }
                    $cands.Add($sp)
                }
            } catch { }
        }
    }
    $fullTarget = ''
    try {
        $gi = Get-Item -LiteralPath $full -Force -ErrorAction Stop
        $t = Get-JsonProp $gi 'Target'
        if ($t) { $fullTarget = Get-FullPathSafe ([string](@($t)[0])) }
    } catch { }
    foreach ($c in $cands) {
        $cf = Get-FullPathSafe $c
        if (-not $cf) { continue }
        $ct = ''
        try {
            $ci = Get-Item -LiteralPath $cf -Force -ErrorAction Stop
            $t2 = Get-JsonProp $ci 'Target'
            if ($t2) { $ct = Get-FullPathSafe ([string](@($t2)[0])) }
        } catch { }
        if ($full -ieq $cf) { return "equals the nvm shim folder $cf" }
        if ($ct -and $full -ieq $ct) { return "equals the nvm shim target $ct" }
        if ($fullTarget -and ($fullTarget -ieq $cf -or ($ct -and $fullTarget -ieq $ct))) { return "links to the nvm shim $cf" }
    }
    return ''
}

# Child env for lane test commands: HOME/USERPROFILE isolation (unless disabled), PATH prepend of NodeDir,
# PSModuleAnalysisCachePath under <LANE>\out\psmodcache (proposal 4.4: the scripts set it, no brief line needed).
function New-LaneEnvMap {
    param(
        [Parameter(Mandatory)][string]$OutDir,
        [string]$NodeDir = '',
        [switch]$NoIsolateHome,
        [string]$BasePath = $env:PATH
    )
    $envMap = @{}
    $notes = New-Object 'System.Collections.Generic.List[string]'
    $homeDir = Join-Path $OutDir 'home'
    $modDir = Join-Path $OutDir 'psmodcache'
    $modCache = Join-Path $modDir 'ModuleAnalysisCache'
    if (-not (Test-Path -LiteralPath $modDir)) { [void](New-Item -ItemType Directory -Force -Path $modDir) }
    $envMap['PSModuleAnalysisCachePath'] = $modCache
    if (-not $NoIsolateHome) {
        if (-not (Test-Path -LiteralPath $homeDir)) { [void](New-Item -ItemType Directory -Force -Path $homeDir) }
        $envMap['HOME'] = $homeDir
        $envMap['USERPROFILE'] = $homeDir
    } else {
        $notes.Add('[lane-test] HOME/USERPROFILE isolation disabled (-NoIsolateHome)')
    }
    if ($NodeDir -and $NodeDir -ne 'none') {
        $envMap['PATH'] = "$NodeDir;$BasePath"
    }
    # Test Turbo: persistent V8 compile cache & Python pycache outside repo (preserves OS TMP/TEMP for safety.mjs)
    $opsBase = Split-Path -Parent $PSScriptRoot
    $nodeCompileDir = Join-Path $opsBase 'cache\node-compile'
    $pyCacheDir     = Join-Path $opsBase 'cache\pycache'
    foreach ($td in @($nodeCompileDir, $pyCacheDir)) {
        if (-not (Test-Path -LiteralPath $td)) { [void](New-Item -ItemType Directory -Force -Path $td) }
    }
    $envMap['NODE_COMPILE_CACHE']  = $nodeCompileDir
    $envMap['PYTHONPYCACHEPREFIX'] = $pyCacheDir
    return [pscustomobject]@{ Env = $envMap; Notes = $notes; Home = $homeDir; PsModCache = $modCache }
}

# Marker printed by the child before the command when -NodeDir is given.
$script:ChildNodeMarker = '[lane-test] child node:'

# cmd.exe argument string. With a NodeDir the child prints its own node version first; '&' has the lowest
# precedence in cmd, so the exit code stays the command's (also for '&&' / '||' inside the command).
# /s + outer quotes pass the command text verbatim (no first/last quote stripping).
function Get-LaneCmdArguments {
    param([Parameter(Mandatory)][string]$Command, [string]$NodeDir = '')
    if ($NodeDir -and $NodeDir -ne 'none') {
        return "/d /s /c `"echo $($script:ChildNodeMarker) & node --version & $Command`""
    }
    return "/d /c $Command"
}

function Get-NodeVersionFromOutput {
    param([string]$Output)
    if (-not $Output) { return '' }
    $lines = @($Output -split "`r?`n")
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i].Trim().StartsWith($script:ChildNodeMarker)) {
            $rest = $lines[$i].Trim().Substring($script:ChildNodeMarker.Length).Trim()
            if ($rest -match '^v\d+\.\d+\.\d+') { return $Matches[0] }
            for ($j = $i + 1; $j -lt [Math]::Min($lines.Count, $i + 4); $j++) {
                $t = $lines[$j].Trim()
                if ($t -match '^v\d+\.\d+\.\d+') { return $Matches[0] }
                if ($t) { break }
            }
            return ''
        }
    }
    return ''
}

# Measure the node version the test path really resolves: same launcher (cmd.exe /d /c), same env, same cwd.
function Get-ChildNodeVersion {
    param([Parameter(Mandatory)][string]$WorkDir, [hashtable]$EnvOverrides = @{})
    try {
        $r = Invoke-HiddenProcess -FilePath 'cmd.exe' -Arguments '/d /c node --version' -WorkingDirectory $WorkDir -EnvOverrides $EnvOverrides
        $m = [regex]::Match([string]$r.Output, 'v\d+\.\d+\.\d+')
        if ($m.Success) { return $m.Value }
    } catch { }
    return ''
}

function Write-CappedOutput {
    param(
        [Parameter(Mandatory)][string]$OutFile,
        [Parameter(Mandatory)][string]$Content,
        [Parameter(Mandatory)][int]$ExitCode,
        [int]$MaxLines = 32
    )
    [System.IO.File]::WriteAllText($OutFile, $Content, $script:Utf8NoBom)
    $lines = @($Content -split "`r?`n")
    Write-Output "OUT: $OutFile | lines: $($lines.Count) | exit: $ExitCode"
    if ($lines.Count -gt $MaxLines) {
        Write-Output "... (truncated to last $MaxLines lines; full output in file above) ..."
        $lines | Select-Object -Last $MaxLines | ForEach-Object { Write-Output $_ }
    } else {
        $lines | ForEach-Object { Write-Output $_ }
    }
}

# ---------------------------------------------------------------------------------------------
# Content tree (test record v2, 2026-12-13): the git tree sha of what is on disk in a work tree.
# Tracked + untracked files, not ignored, minus .devin/ and the -Exclude patterns (lane-generated
# output). A clean tree returns HEAD^{tree} with no extra work. A dirty tree is hashed in a
# throwaway index + throwaway object store under -TempRoot, with the repo's objects as a read-only
# alternate: the repo's index, refs, objects and work tree are never written.
# The same content gives the same sha whether it is a lane's uncommitted work or Jarvis's commit
# of it, so a test result recorded on one is found again on the other.
# Returns $null on any git error (callers then do a normal real run).
# ---------------------------------------------------------------------------------------------
function Get-ContentTree {
    param(
        [Parameter(Mandatory)][string]$WorkDir,
        [string[]]$Exclude = @(),
        [string]$TempRoot = '',
        [string]$OpsDir = ''
    )
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $tmp = $null
    try {
        $head = "$(@(& git -C $WorkDir rev-parse HEAD 2>$null)[0])".Trim()
        if ($LASTEXITCODE -ne 0 -or $head -notmatch '^[0-9a-f]{40,64}$') { return $null }
        $headTree = "$(@(& git -C $WorkDir rev-parse 'HEAD^{tree}' 2>$null)[0])".Trim()
        if ($LASTEXITCODE -ne 0 -or $headTree -notmatch '^[0-9a-f]{40,64}$') { return $null }
        $common = "$(@(& git -C $WorkDir rev-parse --path-format=absolute --git-common-dir 2>$null)[0])".Trim()
        if ($LASTEXITCODE -ne 0 -or -not $common) { return $null }
        $project = Split-Path -Leaf (Split-Path -Parent $common)

        $spec = New-Object 'System.Collections.Generic.List[string]'
        $spec.Add('.'); $spec.Add(':(exclude).devin')
        if ($OpsDir) {
            $workFull = [System.IO.Path]::GetFullPath($WorkDir).TrimEnd('\', '/')
            $opsFull  = [System.IO.Path]::GetFullPath($OpsDir).TrimEnd('\', '/')
            if ($opsFull.Equals($workFull, [System.StringComparison]::OrdinalIgnoreCase)) {
                foreach ($opFolder in @('lanes', 'baselines', 'backups')) {
                    $spec.Add(":(exclude)$opFolder")
                }
            } elseif ($opsFull.StartsWith($workFull + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
                $relOps = ($opsFull.Substring($workFull.Length + 1) -replace '\\', '/').Trim('/')
                if ($relOps) {
                    foreach ($opFolder in @('lanes', 'baselines', 'backups')) {
                        $spec.Add(":(exclude)$relOps/$opFolder")
                    }
                }
            }
        }
        foreach ($e in (Expand-PathList $Exclude)) {
            $p = ($e -replace '\\', '/').Trim('/')
            if ($p) { $spec.Add(":(exclude)$p") }
        }
        $specArr = $spec.ToArray()

        $status = @(& git --no-optional-locks -C $WorkDir status --porcelain --untracked-files=all -- $specArr 2>$null)
        if ($LASTEXITCODE -ne 0) { return $null }
        $status = @($status | Where-Object { $_ })
        if ($status.Count -eq 0) {
            return [pscustomobject]@{ Tree = $headTree; Head = $head; Clean = $true; Project = $project; Common = $common }
        }

        if (-not $TempRoot) { $TempRoot = [IO.Path]::GetTempPath() }
        $tmp = Join-Path $TempRoot ('treekey-' + $PID + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        [void](New-Item -ItemType Directory -Force -Path (Join-Path $tmp 'objects'))
        # The throwaway index/object store reaches ONLY these git child processes: the caller's own
        # environment is never changed (pwsh 7 measured: restoring a GIT_* variable left it set, and every
        # later git call in that process failed with exit 128).
        $gitEnv = @{
            GIT_INDEX_FILE                   = (Join-Path $tmp 'index')
            GIT_OBJECT_DIRECTORY             = (Join-Path $tmp 'objects')
            GIT_ALTERNATE_OBJECT_DIRECTORIES = (Join-Path $common 'objects')
        }
        $quotedSpec = ($specArr | ForEach-Object { '"' + $_ + '"' }) -join ' '
        $r = Invoke-HiddenProcess -FilePath 'git' -Arguments 'read-tree HEAD' -WorkingDirectory $WorkDir -EnvOverrides $gitEnv
        if ($r.ExitCode -ne 0) { return $null }
        # Fast path: only stage the dirty/untracked paths already reported by $status (bit-for-bit identical write-tree SHA, avoids scanning whole repo)
        $dirtyPaths = New-Object 'System.Collections.Generic.List[string]'
        if ($status.Count -le 80) {
            foreach ($sl in $status) {
                if ($sl.Length -lt 4) { continue }
                $rawP = $sl.Substring(3).Trim().Trim('"')
                if ($rawP -match ' -> ') {
                    $parts = $rawP -split ' -> '
                    $dirtyPaths.Add($parts[0].Trim('"'))
                    $dirtyPaths.Add($parts[-1].Trim('"'))
                } elseif ($rawP) {
                    $dirtyPaths.Add($rawP)
                }
            }
        }
        if ($dirtyPaths.Count -gt 0 -and $dirtyPaths.Count -le 80) {
            $quotedDirty = ($dirtyPaths | Select-Object -Unique | ForEach-Object { '"' + $_ + '"' }) -join ' '
            $r = Invoke-HiddenProcess -FilePath 'git' -Arguments "add -A -- $quotedDirty" -WorkingDirectory $WorkDir -EnvOverrides $gitEnv
        } else {
            $r = Invoke-HiddenProcess -FilePath 'git' -Arguments "add -A -- $quotedSpec" -WorkingDirectory $WorkDir -EnvOverrides $gitEnv
        }
        if ($r.ExitCode -ne 0) { return $null }
        $r = Invoke-HiddenProcess -FilePath 'git' -Arguments 'write-tree' -WorkingDirectory $WorkDir -EnvOverrides $gitEnv
        if ($r.ExitCode -ne 0) { return $null }
        $tree = @(("$($r.Output)" -split "`r?`n") | Where-Object { $_ -match '^[0-9a-f]{40,64}$' })[0]
        if (-not $tree) { return $null }
        return [pscustomobject]@{ Tree = $tree; Head = $head; Clean = ($tree -eq $headTree); Project = $project; Common = $common }
    } catch {
        return $null
    } finally {
        if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        $ErrorActionPreference = $prevEap
    }
}

# Command hash shared by lane-test and lane-record (same formula as the 2026-12-07 key, so old records match).
function Get-RecordCmdHash {
    param([string]$Cmd, [string]$Node)
    $norm = (($Cmd -replace '\s+', ' ').Trim().ToLowerInvariant()) + '|node=' + ("$Node".Trim().ToLowerInvariant())
    $sha256 = [Security.Cryptography.SHA256]::Create()
    return ([BitConverter]::ToString($sha256.ComputeHash([Text.Encoding]::UTF8.GetBytes($norm))) -replace '-', '').Substring(0, 12).ToLowerInvariant()
}
