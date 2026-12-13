<#
  Finalizes the SYNTHETIC fixtures for the check-brief-v5 self-test:
  writes fixtures\ops\lanes\demo-lane-t1\STAGE.json with the real sha256 of the fixture ENV.md, env.json
  and STAGE.md, and puts the STAGE.md sha8 into fixtures\sample-brief.md. Idempotent. Writes only under
  this folder. PS 5.1 and pwsh compatible, ASCII only.
#>
param([string]$Root = $PSScriptRoot)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Get-Sha256Hex([string]$Path) {
    $raw = [System.IO.File]::ReadAllBytes($Path)
    $ms = New-Object System.IO.MemoryStream($raw.Length)
    try {
        for ($i = 0; $i -lt $raw.Length; $i++) {
            if ($raw[$i] -eq 13 -and ($i + 1) -lt $raw.Length -and $raw[$i + 1] -eq 10) { continue }
            $ms.WriteByte($raw[$i])
        }
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { $h = $sha.ComputeHash($ms.ToArray()) } finally { $sha.Dispose() }
    } finally {
        $ms.Dispose()
    }
    return ([System.BitConverter]::ToString($h).Replace('-', '').ToLowerInvariant())
}

$fx = Join-Path $Root 'fixtures'
$ops = Join-Path $fx 'ops'
$lane = 'demo-lane-t1'
$laneDir = Join-Path $ops "lanes\$lane"
$envMd = Join-Path $ops 'maps\demo\ENV.md'
$envJson = Join-Path $ops 'maps\demo\env.json'
$stageMd = Join-Path $laneDir 'STAGE.md'
$machine = Join-Path $ops 'machine\MACHINE.json'
$brief = Join-Path $fx 'sample-brief.md'

$machineObj = [System.IO.File]::ReadAllText($machine, [System.Text.Encoding]::UTF8) | ConvertFrom-Json

$synOps = 'D:\synthetic\ops'
$synLaneDir = "$synOps\lanes\$lane"
$stage = [ordered]@{
    schema = 'agentops-stage/1'; lane = $lane; project = 'demo'; kind = 'FIX'; agent = 'Claude Code CLI'
    staged_at = '2026-12-07 06:10'
    repo = 'D:\synthetic\demo'; work = "D:\synthetic\demo-wt\$lane"; branch = "lane/$lane"
    base = '0123abcd4567ef890123abcd4567ef890123abcd'
    owned = @('src/calc.js', 'test/**/new-*.mjs')
    allowedGenerated = @()
    sources = @('src/calc.js', 'test/helpers.mjs')
    env = [ordered]@{ md = "$synOps\maps\demo\ENV.md"; json = "$synOps\maps\demo\env.json"; env_version = 3; env_sha256 = (Get-Sha256Hex $envMd); envjson_sha256 = (Get-Sha256Hex $envJson) }
    machine = [ordered]@{ path = "$synOps\machine\MACHINE.json"; fingerprint = $machineObj.fingerprint.sha256; measured_at = $machineObj.measured_at }
    deps = [ordered]@{ mode = 'junction'; junctions = @([ordered]@{ path = "D:\synthetic\demo-wt\$lane\node_modules"; target = 'D:\synthetic\demo\node_modules' }); venv = $null }
    runtime = [ordered]@{ pin = 'v22.0.0'; measured = 'v22.0.0'; nodeDir = 'D:\synthetic\nvm\installs\v22.0.0'; how = 'synthetic' }
    tests = [ordered]@{ cwd = "D:\synthetic\demo-wt\$lane"; full = 'npm test'; fullMinutes = 3 }
    baseline = [ordered]@{ command = 'npm test'; exit = 1; pass = 40; fail = 1; failing = @('desktop-path'); knownRed = @('desktop-path'); newRed = @(); out = 'synthetic'; reused = $false }
    s0 = [ordered]@{ path = "$synLaneDir\out\S0.txt"; lines = 1; expectedForeign = @('.devin/') }
    home = "$synLaneDir\out\home"
    psModuleAnalysisCachePath = "$synLaneDir\out\psmodcache\ModuleAnalysisCache"
    stage_md_sha256 = (Get-Sha256Hex $stageMd)
    steps = @([ordered]@{ n = 8; name = 'write'; ok = $true; detail = 'SYNTHETIC FIXTURE' })
}
[System.IO.File]::WriteAllText((Join-Path $laneDir 'STAGE.json'), (($stage | ConvertTo-Json -Depth 8) -replace "`r`n", "`n"), $utf8NoBom)

$sha8 = $stage.stage_md_sha256.Substring(0, 8)
$text = [System.IO.File]::ReadAllText($brief, [System.Text.Encoding]::UTF8)
$text = [regex]::Replace($text, '\(sha256 [0-9a-f]{8}\)', "(sha256 $sha8)")
[System.IO.File]::WriteAllText($brief, ($text -replace "`r`n", "`n"), $utf8NoBom)

Write-Output "FIXTURES OK | STAGE.json written | stage_md sha8=$sha8 | env_sha256=$($stage.env.env_sha256.Substring(0,8))"
