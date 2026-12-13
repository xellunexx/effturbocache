# fake-claude.ps1 - zero-token stand-in for claude.exe, used only by verify\claude-orch-selftest\run-selftest.ps1.
# Takes the argv the mirror transport builds (-p --session-id <id> --output-format json ...), reads the prompt
# from stdin, appends a transcript to $env:FAKE_CLAUDE_PROJECTS\<encoded cwd>\<id>.jsonl (same layout as
# claude 2.1.337), records its argv/pid in $env:FAKE_CLAUDE_CTL, then waits (50 ms polls, 120 s cap) for
# <ctl>\<id>.release. The release file's text becomes the final assistant message and the result JSON on stdout.
# Release text 'NORESULT:<msg>' writes a result JSON WITHOUT a "result" field (tests the transcript fallback).
# ASCII only.

$ErrorActionPreference = 'Stop'
$sid = ''
for ($i = 0; $i -lt $args.Count; $i++) {
    if ($args[$i] -eq '--session-id' -and ($i + 1) -lt $args.Count) { $sid = [string]$args[$i + 1] }
}
$promptText = [Console]::In.ReadToEnd()
$proj = $env:FAKE_CLAUDE_PROJECTS
$ctl  = $env:FAKE_CLAUDE_CTL
$enc  = New-Object System.Text.UTF8Encoding($false)
$cwd  = (Get-Location).Path
$folder = Join-Path $proj (($cwd.TrimEnd('\')) -replace '[:\\/._]', '-')
[void](New-Item -ItemType Directory -Force -Path $folder)
$tr = Join-Path $folder "$sid.jsonl"
$u = [ordered]@{ type = 'user'; sessionId = $sid; message = [ordered]@{ role = 'user'; content = $promptText } }
[System.IO.File]::AppendAllText($tr, ($u | ConvertTo-Json -Compress -Depth 6) + "`n", $enc)
[System.IO.File]::WriteAllText((Join-Path $ctl "$sid.argv.txt"), ($args -join "`n"), $enc)
[System.IO.File]::WriteAllText((Join-Path $ctl "$sid.started"), [string]$PID, $enc)

$release = Join-Path $ctl "$sid.release"
$deadline = (Get-Date).AddSeconds(120)
while (-not (Test-Path -LiteralPath $release)) {
    if ((Get-Date) -gt $deadline) { break }
    [System.Threading.Thread]::Sleep(50)
}
$text = 'timeout'
if (Test-Path -LiteralPath $release) { $text = ([System.IO.File]::ReadAllText($release, $enc)).Trim() }
$noResult = $false
if ($text.StartsWith('NORESULT:')) { $noResult = $true; $text = $text.Substring(9) }
if (-not $text) { $text = 'HANDOFF: DONE (fake worker)' }

$a = [ordered]@{ type = 'assistant'; sessionId = $sid; message = [ordered]@{ role = 'assistant'; stop_reason = 'end_turn'; content = @([ordered]@{ type = 'text'; text = $text }) } }
[System.IO.File]::AppendAllText($tr, ($a | ConvertTo-Json -Compress -Depth 8) + "`n", $enc)
$res = [ordered]@{ type = 'result'; subtype = 'success'; is_error = $false; session_id = $sid; total_cost_usd = 0; terminal_reason = 'completed' }
if (-not $noResult) { $res['result'] = $text }
[Console]::Out.Write(($res | ConvertTo-Json -Compress))
exit 0
