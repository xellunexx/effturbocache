<#
.SYNOPSIS
    Idempotent installer wiring AgentOps Rule J7/J8 Warm-Cache & Impacted Test Runner + CODEMAP.md into any Node or Python repo.
.EXAMPLE
    powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File ".\scripts\install-warm-turbo.ps1" -Repo "C:\path\to\repo" -Project "myapp" -Kind node
#>
param(
    [Parameter(Mandatory)][string]$Repo,
    [Parameter(Mandatory)][string]$Project,
    [ValidateSet('node','python')][string]$Kind = 'node',
    [string]$Ops = '',
    [string]$NodeExe = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $Ops) { $Ops = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path }

if (-not (Test-Path -LiteralPath $Repo -PathType Container)) { throw "Repo not found: $Repo" }
$repoFull = (Resolve-Path -LiteralPath $Repo).Path
$tplDir = Join-Path $Ops 'skills\fast-tests\templates'

if ($Kind -eq 'node') {
    $destDir = Join-Path $repoFull 'test'
    if (-not (Test-Path -LiteralPath $destDir)) { New-Item -ItemType Directory -Force -Path $destDir | Out-Null }
    $dest = Join-Path $destDir 'run-turbo-warm.mjs'
    Copy-Item -Force (Join-Path $tplDir 'run-turbo-warm.mjs') $dest
    Write-Output "INSTALLED NODE WARM RUNNER: $dest"
} else {
    $destDir = Join-Path $repoFull 'tools'
    if (-not (Test-Path -LiteralPath $destDir)) { New-Item -ItemType Directory -Force -Path $destDir | Out-Null }
    $dest = Join-Path $destDir 'run-pytest-warm.py'
    Copy-Item -Force (Join-Path $tplDir 'run-pytest-warm.py') $dest
    Write-Output "INSTALLED PYTHON WARM RUNNER: $dest"
}

$node = if ($NodeExe) { $NodeExe } else { (Get-Command node -ErrorAction Stop).Source }
$mapOut = Join-Path $Ops "maps\$Project\CODEMAP.md"
& $node (Join-Path $Ops 'scripts\gen-codemap.mjs') --root $repoFull --out $mapOut
if ($LASTEXITCODE -ne 0) { throw "gen-codemap.mjs failed" }

Write-Output "INSTALL WARM TURBO OK | project=$Project | kind=$Kind | codemap=$mapOut"
exit 0
