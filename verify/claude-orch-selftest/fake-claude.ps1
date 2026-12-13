# fake-claude.ps1 - zero-token stand-in for claude.exe, used only by verify\claude-orch-selftest\run-selftest.ps1.
# Takes the argv the mirror transport builds (-p --session-id <id> --output-format json ...), reads the prompt
# from stdin, appends a transcript to $env:FAKE_CLAUDE_PROJECTS\<encoded cwd>\<id>.jsonl (same layout as
# claude 2.1.337), records its argv/pid in $env:FAKE_CLAUDE_CTL, then waits (50 ms polls, 120 s cap) for
# <ctl>\<id>.release. The release file's text becomes the final assistant message and the result JSON on stdout.
# Release text 'NORESULT:<msg>' writes a result JSON WITHOUT a "result" field (tests the transcript fallback).
# --resume <id> continues transcript <id> (the -ReuseEvaluator path). $env:FAKE_CLAUDE_AUTORELEASE = text: do not
# wait for a release file, answer with that text at once. $env:FAKE_CLAUDE_CONTEXT = N: the assistant line carries
# usage {input_tokens 10, cache_creation_input_tokens 0, cache_read_input_tokens N-10} (context = N).
# ASCII only.

$ErrorActionPreference = 'Stop'
$sid = ''
for ($i = 0; $i -lt $args.Count; $i++) {
    if (($args[$i] -eq '--session-id' -or $args[$i] -eq '--resume') -and ($i + 1) -lt $args.Count) { $sid = [string]$args[$i + 1] }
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
$text = 'timeout'
if ($env:FAKE_CLAUDE_AUTORELEASE) {
    $text = [string]$env:FAKE_CLAUDE_AUTORELEASE
} else {
    $deadline = (Get-Date).AddSeconds(120)
    while (-not (Test-Path -LiteralPath $release)) {
        if ((Get-Date) -gt $deadline) { break }
        [System.Threading.Thread]::Sleep(50)
    }
    if (Test-Path -LiteralPath $release) { $text = ([System.IO.File]::ReadAllText($release, $enc)).Trim() }
}
$noResult = $false
if ($text.StartsWith('NORESULT:')) { $noResult = $true; $text = $text.Substring(9) }
if (-not $text) { $text = 'HANDOFF: DONE (fake worker)' }

$a = [ordered]@{ type = 'assistant'; sessionId = $sid; message = [ordered]@{ role = 'assistant'; stop_reason = 'end_turn'; content = @([ordered]@{ type = 'text'; text = $text }) } }
$ctxN = 0
if ($env:FAKE_CLAUDE_CONTEXT -and [int]::TryParse([string]$env:FAKE_CLAUDE_CONTEXT, [ref]$ctxN) -and $ctxN -ge 10) {
    $a.message['usage'] = [ordered]@{ input_tokens = 10; cache_creation_input_tokens = 0; cache_read_input_tokens = ($ctxN - 10); output_tokens = 5 }
}
[System.IO.File]::AppendAllText($tr, ($a | ConvertTo-Json -Compress -Depth 8) + "`n", $enc)
$res = [ordered]@{ type = 'result'; subtype = 'success'; is_error = $false; session_id = $sid; total_cost_usd = 0; terminal_reason = 'completed' }
if (-not $noResult) { $res['result'] = $text }
[Console]::Out.Write(($res | ConvertTo-Json -Compress))
exit 0
