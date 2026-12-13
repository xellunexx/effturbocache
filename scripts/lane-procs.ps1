param(
    [Parameter(Mandatory)][ValidateSet('Snapshot','Audit','Sweep')][string]$Mode,
    [Parameter(Mandatory)][string]$Lane,
    [Parameter(Mandatory)][string]$Work,
    [string]$Ops = 'C:\Users\ochak\agentops',
    [string[]]$AllowNames = @(),
    [int[]]$AllowPids = @()
)

# Rule K mechanical guard: snapshot baseline PIDs at lane init; audit or sweep lingering
# delivery/helper processes tied to <WORK> or <LANE> before reporting DONE/PARTIAL/BLOCKED.
# Compatible with Windows PowerShell 5.1 and pwsh 7. ASCII-safe.

$ErrorActionPreference = 'Stop'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

$laneDir  = Join-Path $Ops "lanes\$Lane"
$outDir   = Join-Path $laneDir 'out'
if (-not (Test-Path -LiteralPath $outDir)) { [void](New-Item -ItemType Directory -Force -Path $outDir) }
$snapPath  = Join-Path $outDir 'procs-start.json'
$auditPath = Join-Path $outDir 'procs-audit.txt'

function Get-AllProcs {
    @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | ForEach-Object {
        [pscustomobject]@{
            ProcessId       = [int]$_.ProcessId
            ParentProcessId = [int]$_.ParentProcessId
            Name            = [string]$_.Name
            CreationDate    = if ($_.CreationDate) { $_.CreationDate.ToUniversalTime().ToString('o') } else { '' }
            CommandLine     = if ($_.CommandLine) { [string]$_.CommandLine } else { '' }
        }
    })
}

function Get-AncestorSet([object[]]$Procs, [int]$StartPid) {
    $byId = @{}
    foreach ($p in $Procs) { $byId[$p.ProcessId] = $p.ParentProcessId }
    $anc = New-Object 'System.Collections.Generic.HashSet[int]'
    $cur = $StartPid
    $guard = 0
    while ($cur -gt 0 -and $guard -lt 64) {
        [void]$anc.Add($cur)
        if (-not $byId.ContainsKey($cur)) { break }
        $nxt = $byId[$cur]
        if ($nxt -eq $cur -or $anc.Contains($nxt)) { break }
        $cur = $nxt
        $guard++
    }
    return ,$anc
}

function Expand-NameSet([string[]]$Items) {
    $set = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($raw in $Items) {
        if (-not $raw) { continue }
        foreach ($part in ($raw -split ',')) {
            $t = $part.Trim()
            if ($t) {
                [void]$set.Add($t)
                if ($t -notmatch '\.exe$') { [void]$set.Add("$t.exe") }
            }
        }
    }
    return ,$set
}

$allNow = Get-AllProcs

if ($Mode -eq 'Snapshot') {
    $baseline = [ordered]@{
        schema     = 'agentops-procs/1'
        lane       = $Lane
        work       = [System.IO.Path]::GetFullPath($Work)
        capturedAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        pids       = @($allNow | ForEach-Object { "$($_.ProcessId)|$($_.CreationDate)" })
    }
    [System.IO.File]::WriteAllText($snapPath, ($baseline | ConvertTo-Json -Depth 4), $utf8NoBom)
    Write-Output "PROCS SNAPSHOT OK | lane=$Lane | baseline_count=$($allNow.Count) | file=out\procs-start.json"
    exit 0
}

# Build baseline lookup (PID|CreationDate) so PID reuse is never misclassified as pre-existing
$baseSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
if (Test-Path -LiteralPath $snapPath) {
    try {
        $snapObj = Get-Content -LiteralPath $snapPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($k in @($snapObj.pids)) { if ($k) { [void]$baseSet.Add([string]$k) } }
    } catch { }
}

$ancestors = Get-AncestorSet -Procs $allNow -StartPid $PID
$allowNameSet = Expand-NameSet -Items $AllowNames
$allowPidSet  = New-Object 'System.Collections.Generic.HashSet[int]'
foreach ($ap in $AllowPids) { [void]$allowPidSet.Add([int]$ap) }

$workFull = [System.IO.Path]::GetFullPath($Work).TrimEnd('\', '/')
$laneFull = [System.IO.Path]::GetFullPath($laneDir).TrimEnd('\', '/')
$workFwd  = $workFull -replace '\\', '/'
$laneFwd  = $laneFull -replace '\\', '/'

# Candidates: started AFTER baseline snapshot, NOT in our own ancestor chain,
# and CommandLine explicitly references <WORK> or <LANE>.
$candidates = New-Object 'System.Collections.Generic.List[object]'
$approved   = New-Object 'System.Collections.Generic.List[object]'

foreach ($p in $allNow) {
    if ($ancestors.Contains($p.ProcessId)) { continue }
    $key = "$($p.ProcessId)|$($p.CreationDate)"
    if ($baseSet.Contains($key)) { continue }
    $cmd = $p.CommandLine
    if (-not $cmd) { continue }
    $matchesLane = (
        $cmd.IndexOf($workFull, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or
        $cmd.IndexOf($workFwd,  [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or
        $cmd.IndexOf($laneFull, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or
        $cmd.IndexOf($laneFwd,  [System.StringComparison]::OrdinalIgnoreCase) -ge 0
    )
    if (-not $matchesLane) { continue }
    if ($allowPidSet.Contains($p.ProcessId) -or $allowNameSet.Contains($p.Name)) {
        $approved.Add($p)
    } else {
        $candidates.Add($p)
    }
}

$stoppedList = New-Object 'System.Collections.Generic.List[string]'
$stillAlive  = New-Object 'System.Collections.Generic.List[object]'

if ($Mode -eq 'Sweep' -and $candidates.Count -gt 0) {
    foreach ($c in $candidates) {
        try {
            $tk = Start-Process -FilePath 'taskkill.exe' -ArgumentList "/PID $($c.ProcessId) /T /F" -WindowStyle Hidden -PassThru -Wait
            if ($tk.ExitCode -eq 0 -or -not (Get-Process -Id $c.ProcessId -ErrorAction SilentlyContinue)) {
                $stoppedList.Add("$($c.Name):$($c.ProcessId)")
            } else {
                $stillAlive.Add($c)
            }
        } catch {
            if (-not (Get-Process -Id $c.ProcessId -ErrorAction SilentlyContinue)) {
                $stoppedList.Add("$($c.Name):$($c.ProcessId)")
            } else {
                $stillAlive.Add($c)
            }
        }
    }
} else {
    foreach ($c in $candidates) { $stillAlive.Add($c) }
}

$stoppedText = if ($stoppedList.Count -gt 0) { $stoppedList -join ', ' } else { 'none' }
$leftItems = New-Object 'System.Collections.Generic.List[string]'
foreach ($a in $approved)   { $leftItems.Add("$($a.Name):$($a.ProcessId) [approved]") }
foreach ($s in $stillAlive) { $leftItems.Add("$($s.Name):$($s.ProcessId) [UNAPPROVED]") }
$leftCount = $approved.Count + $stillAlive.Count
$leftText  = if ($leftCount -gt 0) { $leftItems -join ', ' } else { '0' }

$summary = "PROCESSES: $($stoppedList.Count) stopped ($stoppedText) | $leftCount left running ($leftText)"
$reportLines = New-Object 'System.Collections.Generic.List[string]'
$reportLines.Add($summary)
foreach ($s in $stillAlive) {
    $clip = if ($s.CommandLine.Length -gt 200) { $s.CommandLine.Substring(0, 200) + '...' } else { $s.CommandLine }
    $reportLines.Add("  UNAPPROVED pid=$($s.ProcessId) name=$($s.Name) cmd=$clip")
}
foreach ($a in $approved) {
    $clip = if ($a.CommandLine.Length -gt 200) { $a.CommandLine.Substring(0, 200) + '...' } else { $a.CommandLine }
    $reportLines.Add("  APPROVED   pid=$($a.ProcessId) name=$($a.Name) cmd=$clip")
}
[System.IO.File]::WriteAllText($auditPath, ($reportLines -join "`r`n") + "`r`n", $utf8NoBom)

Write-Output $summary
if ($stillAlive.Count -gt 0) {
    Write-Output "RULE K FAIL: $($stillAlive.Count) unapproved lane process(es) still running (details: out\procs-audit.txt)"
    exit 5
}
exit 0
