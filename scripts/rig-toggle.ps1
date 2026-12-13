<#
.SYNOPSIS
    Master ON/OFF/STATUS toggle for the Windows AgentOps Orchestrator and portable EffTurboCache CLI.
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\rig-toggle.ps1 -Action off -Reason "baseline test"
#>
param(
    [ValidateSet('on','off','status')][string]$Action = 'status',
    [string]$Reason = '',
    [string]$Ops = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

if (-not $Ops) { $Ops = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path }
$rigModeFile = Join-Path $Ops 'orchestrator\rig-mode.json'
$effHome = if ($env:EFFTURBO_HOME) { $env:EFFTURBO_HOME } else { Join-Path $HOME '.effturbocache' }
$cliModeFile = Join-Path $effHome 'mode.json'

function Read-RigMode {
    if ($env:EFFTURBO_DISABLED -eq '1' -or $env:EFFTURBO_MODE -eq 'off') {
        return [pscustomobject]@{ enabled = $false; source = 'env'; reason = 'env override' }
    }
    if (Test-Path -LiteralPath $rigModeFile -PathType Leaf) {
        try {
            $d = Get-Content -LiteralPath $rigModeFile -Raw -Encoding UTF8 | ConvertFrom-Json
            return [pscustomobject]@{ enabled = [bool]$d.enabled; source = 'rig-mode.json'; reason = [string]$d.reason }
        } catch {}
    }
    return [pscustomobject]@{ enabled = $true; source = 'default'; reason = '' }
}

if ($Action -eq 'status') {
    $st = Read-RigMode
    $cliSt = 'ON'
    if (Test-Path -LiteralPath $cliModeFile -PathType Leaf) {
        try { if ((Get-Content -LiteralPath $cliModeFile -Raw -Encoding UTF8 | ConvertFrom-Json).enabled -eq $false) { $cliSt = 'OFF' } } catch {}
    }
    $tag = if ($st.enabled) { 'ON' } else { 'OFF' }
    Write-Output "RIG_MODE=$tag | CLI_MODE=$cliSt | source=$($st.source) | file=$rigModeFile$(if ($st.reason) { " | reason=$($st.reason)" })"
    exit 0
}

$enabled = ($Action -eq 'on')
$nowUtc = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
$rigObj = [ordered]@{ schema = 'agentops-rig-mode/1'; enabled = $enabled; updated_utc = $nowUtc; reason = $Reason }
$cliObj = [ordered]@{ schema = 'effturbocache-mode/1'; enabled = $enabled; updated_utc = $nowUtc; reason = $Reason }

[void](New-Item -ItemType Directory -Force -Path (Split-Path -Parent $rigModeFile))
[void](New-Item -ItemType Directory -Force -Path (Split-Path -Parent $cliModeFile))
[System.IO.File]::WriteAllText($rigModeFile, (($rigObj | ConvertTo-Json -Depth 4) -replace "`r`n", "`n") + "`n", $utf8NoBom)
[System.IO.File]::WriteAllText($cliModeFile, (($cliObj | ConvertTo-Json -Depth 4) -replace "`r`n", "`n") + "`n", $utf8NoBom)

$tag = if ($enabled) { 'ON' } else { 'OFF' }
Write-Output "RIG_MODE=$tag | CLI_MODE=$tag | synced=$($rigModeFile) & $($cliModeFile)$(if ($Reason) { " | reason=$Reason" })"
exit 0
