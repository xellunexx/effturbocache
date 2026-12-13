<#
  Self-test for briefs\check-brief-v5.ps1 on SYNTHETIC fixtures.
  Every case gets its own sandbox copy under out\<engine>\<case>\ (fake ops root + brief), applies one
  mutation, runs the checker hidden under -Engine (powershell.exe = Windows PowerShell 5.1, or pwsh),
  and asserts exit code, an expected output pattern and the number of " - " reason lines.
  Writes only under this folder. PS 5.1 and pwsh compatible, ASCII only.
#>
param(
    [string]$Engine = 'powershell.exe',
    [string]$Checker = '',
    [string]$Root = $PSScriptRoot
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
if (-not $Checker) { $Checker = Join-Path (Split-Path -Parent (Split-Path -Parent $Root)) 'briefs\check-brief-v5.ps1' }

$fx = Join-Path $Root 'fixtures'
$engineTag = [System.IO.Path]::GetFileNameWithoutExtension($Engine)
$outRoot = Join-Path $Root "out\$engineTag"
if (Test-Path -LiteralPath $outRoot) { Remove-Item -LiteralPath $outRoot -Recurse -Force }
[void](New-Item -ItemType Directory -Path $outRoot -Force)

function Invoke-Hidden {
    param([string]$Exe, [string[]]$ArgList)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = (($ArgList | ForEach-Object { '"' + ($_ -replace '"', '\"') + '"' }) -join ' ')
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $stdout = $p.StandardOutput.ReadToEnd()
    $stderr = $p.StandardError.ReadToEnd()
    $p.WaitForExit()
    return [pscustomobject]@{ Exit = $p.ExitCode; Out = $stdout; Err = $stderr }
}

function Read-Text([string]$Path) { return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8) }
function Write-Text([string]$Path, [string]$Text) { [System.IO.File]::WriteAllText($Path, $Text, $utf8NoBom) }
function Set-BriefText([string]$Brief, [string]$Old, [string]$New) {
    $t = Read-Text $Brief
    if ($t.IndexOf($Old, [System.StringComparison]::Ordinal) -lt 0) { throw "mutation anchor not found: $Old" }
    Write-Text $Brief ($t.Replace($Old, $New))
}

$deployBlockNoLine = @'
- **DEPLOY**
  - **Recipe:** `<OPS>\maps\demo\ENV.md` section `Deploy` (command, precondition, health check) is the only deploy recipe; never improvise another.
  - **Item 1 (precondition):** the deploy checkout named in ENV.md section Deploy must be clean. Set foreign uncommitted files aside with `<OPS>\scripts\lane-setaside.ps1`.
  - **Item 2:** Run the ENV.md deploy command; save output and exit code under `<LANE>\out\`.
  - **Item 3:** Run the ENV.md health check; save its output.
  - **Closing:** Restore the set-aside files with `lane-setaside.ps1`. Update `HANDOFF.md`.

'@
$deployBlockWithLine = $deployBlockNoLine.Replace("- **DEPLOY**`r`n", "- **DEPLOY**`r`n  - **Deploy allowed:** yes (Xel, 2026-12-07 06:20)`r`n").Replace("- **DEPLOY**`n  - **Recipe", "- **DEPLOY**`n  - **Deploy allowed:** yes (Xel, 2026-12-07 06:20)`n  - **Recipe")

function Set-DeployKind([string]$Brief, [string]$Block) {
    $t = Read-Text $Brief
    $t = $t.Replace('# BRIEF v5 | demo-lane-t1 | turn 1 | FIX', '# BRIEF v5 | demo-lane-t1 | turn 1 | DEPLOY')
    $t = [regex]::Replace($t, '(?s)- \*\*FIX\*\*.*?(?=## 6\. )', $Block.Replace('$', '$$'))
    Write-Text $Brief $t
}

$v4ShellParagraph = @'
- **Shell discipline (every command, no exceptions; each line below killed a real lane command):**
  - FIRST command of the lane: `echo $PSVersionTable.PSVersion`.
  - PowerShell syntax only. Never bash or cmd syntax.
  - Never nest PowerShell inside cmd quotes or cmd inside PowerShell quotes.
'@

# name, mutation, expected exit, expected regex, expected reason-line count, emit?
$cases = @(
    @{ n = 'ok';                 exit = 0; rx = '(?m)^CANON OK \| kind=FIX \| no-emit'; reasons = 0; m = { param($o, $b) } },
    @{ n = 'ok-emit';            exit = 0; rx = '(?m)^CANON OK \| kind=FIX \| issued='; reasons = 0; emit = $true; m = { param($o, $b) } },
    @{ n = 'stage-missing';      exit = 1; rx = '(?m)^ - STAGE missing: '; reasons = 1; m = { param($o, $b) Remove-Item -LiteralPath (Join-Path $o 'lanes\demo-lane-t1\STAGE.json') } },
    @{ n = 'base-mismatch';      exit = 1; rx = '(?m)^ - Base mismatch: brief <BASE>=fedcba98'; reasons = 1; m = { param($o, $b) Set-BriefText $b '0123abcd' 'fedcba98' } },
    @{ n = 'owned-mismatch';     exit = 1; rx = '(?m)^ - Owned mismatch: brief Write list vs STAGE\.json owned; only in brief: \[test/\*\*/new-\*\.mjs\]'; reasons = 1; m = { param($o, $b)
            $p = Join-Path $o 'lanes\demo-lane-t1\STAGE.json'
            $j = Read-Text $p | ConvertFrom-Json
            $j.owned = @('src/calc.js')
            Write-Text $p ($j | ConvertTo-Json -Depth 8) } },
    @{ n = 'env-edited';         exit = 1; rx = '(?m)^ - CANON FAIL: restage\r?$'; reasons = 1; m = { param($o, $b)
            $p = Join-Path $o 'maps\demo\ENV.md'
            Write-Text $p ((Read-Text $p) + "- tools: a line added after staging`n") } },
    @{ n = 'env-version';        exit = 1; rx = '(?m)^ - env_version mismatch: brief says 4, profile maps\\demo\\env\.json says 3'; reasons = 1; m = { param($o, $b) Set-BriefText $b 'env_version 3.' 'env_version 4.' } },
    @{ n = 'wrong-shell';        exit = 1; rx = "(?m)^ - Exec shell mismatch: brief says 'Windows PowerShell 5\.1'"; reasons = 1; m = { param($o, $b) Set-BriefText $b 'Git Bash + PowerShell 7 tool (from MACHINE.json)' 'Windows PowerShell 5.1 (from MACHINE.json)' } },
    @{ n = 'v4-shell-left';      exit = 1; rx = '(?m)^ - Section 5 still carries the v4 shell paragraph'; reasons = 1; m = { param($o, $b)
            Set-BriefText $b "- Probe scripts take store paths" ($v4ShellParagraph.Replace("`r`n", "`n") + "`n- Probe scripts take store paths") } },
    @{ n = 'deploy-no-line';     exit = 1; rx = '(?m)^ - Kind DEPLOY needs the line "Deploy allowed: yes \(Xel, YYYY-MM-DD HH:mm\)"'; reasons = 1; m = { param($o, $b) Set-DeployKind $b $deployBlockNoLine } },
    @{ n = 'deploy-with-line';   exit = 0; rx = '(?m)^CANON OK \| kind=DEPLOY \| no-emit'; reasons = 0; m = { param($o, $b) Set-DeployKind $b $deployBlockWithLine } },
    @{ n = 'stage-sha8-mismatch'; exit = 1; rx = '(?m)^ - STAGE_SHA8 mismatch: brief says deadbeef'; reasons = 1; m = { param($o, $b)
            $t = Read-Text $b
            Write-Text $b ([regex]::Replace($t, '\(sha256 [0-9a-f]{8}\)', '(sha256 deadbeef)')) } },
    @{ n = 'stage-md-edited';    exit = 1; rx = '(?m)^   why: STAGE\.md changed after staging'; reasons = 2; m = { param($o, $b)
            # 2 reasons by design: the receipt drifted (restage) AND the brief's STAGE_SHA8 no longer matches it
            $p = Join-Path $o 'lanes\demo-lane-t1\STAGE.md'
            Write-Text $p ((Read-Text $p) + "- edited after staging`n") } },
    @{ n = 'machine-drift';      exit = 1; rx = '(?m)^   why: MACHINE\.json re-measured'; reasons = 1; m = { param($o, $b)
            $p = Join-Path $o 'machine\MACHINE.json'
            Write-Text $p ((Read-Text $p).Replace('5f1e0b9a2c3d', '000000000000')) } },
    @{ n = 'owned-inside-brief'; exit = 1; rx = '(?m)^ - Owned mismatch inside the brief: -Owned "src/calc.js"'; reasons = 1; m = { param($o, $b)
            $t = Read-Text $b
            $i = $t.IndexOf('-Owned "src\calc.js, test/**/new-*.mjs"')
            Write-Text $b ($t.Substring(0, $i) + '-Owned "src/calc.js"' + $t.Substring($i + '-Owned "src\calc.js, test/**/new-*.mjs"'.Length)) } },
    @{ n = 'v4-placeholder';     exit = 1; rx = '(?m)^ - Unfilled placeholders \(1\): \{\{GOAL_ONE_SENTENCE\}\}'; reasons = 1; m = { param($o, $b) Set-BriefText $b '- **Goal:** Make' '- **Goal:** {{GOAL_ONE_SENTENCE}} Make' } },
    @{ n = 'devin-agent-ok';     exit = 0; rx = '(?m)^CANON OK \| kind=FIX \| no-emit'; reasons = 0; m = { param($o, $b)
            Set-BriefText $b 'Claude Code CLI (Claude Opus 5.5, `claude-opus-5-5`)' 'Devin CLI (synthetic-model)'
            Set-BriefText $b 'Git Bash + PowerShell 7 tool (from MACHINE.json)' 'cmd.exe or Git Bash (varies per session) (from MACHINE.json)' } },
    # 2026-12-13: one edit (the Section 2 Write list) used to print the inside-brief line once per -Owned command (3x) plus the
    # STAGE line; each distinct reason now prints once (2 reasons: Write list vs the -Owned commands, Write list vs STAGE.json).
    @{ n = 'owned-write-list-only'; exit = 1; rx = '(?m)^ - Owned mismatch inside the brief: -Owned "src\\calc\.js, test/\*\*/new-\*\.mjs" differs'; reasons = 2; m = { param($o, $b)
            Set-BriefText $b '- **Write (you own):** `src\calc.js, test/**/new-*.mjs`' '- **Write (you own):** `src\calc.js, test/**/new-*.mjs, src/extra.js`' } },
    # 2026-12-13: an emitted worker (gate's own Issued stamp) is refused when the run would emit; -NoEmit keeps today's verdict and output.
    @{ n = 'worker-input-emit';  exit = 1; rx = '(?m)^ - Input is an emitted worker brief'; reasons = 1; emit = $true; m = { param($o, $b)
            Set-BriefText $b '# BRIEF v5 | demo-lane-t1 | turn 1 | FIX' "# BRIEF v5 | demo-lane-t1 | turn 1 | FIX`n> Issued: 2026-12-13 09:00 Europe/Sofia (CANON OK)" } },
    @{ n = 'worker-input-noemit'; exit = 0; rx = '\ACANON OK \| kind=FIX \| no-emit\r?\n?\z'; reasons = 0; m = { param($o, $b)
            Set-BriefText $b '# BRIEF v5 | demo-lane-t1 | turn 1 | FIX' "# BRIEF v5 | demo-lane-t1 | turn 1 | FIX`n> Issued: 2026-12-13 09:00 Europe/Sofia (CANON OK)" } },
    # name branch of the refusal (no stamp in the text): any casing of .worker.md; source name derived generically
    @{ n = 'worker-name-emit';   in = 'brief.worker.md'; exit = 1; rx = '(?m)^ - Input is an emitted worker brief \(its name ends in \.worker\.md\): gate its source \.md instead \(by name: brief\.md\)'; reasons = 1; emit = $true; m = { param($o, $b) } },
    @{ n = 'worker-name-case-emit'; in = 'brief.WORKER.md'; exit = 1; rx = '(?m)^ - Input is an emitted worker brief \(its name ends in \.worker\.md\): gate its source \.md instead \(by name: brief\.md\)'; reasons = 1; emit = $true; m = { param($o, $b) } }
)

$log = New-Object 'System.Collections.Generic.List[string]'
$failed = 0
$verOut = Invoke-Hidden $Engine @('-NoProfile', '-Command', '$PSVersionTable.PSVersion.ToString()')
$log.Add("ENGINE $Engine version $($verOut.Out.Trim())")
foreach ($c in $cases) {
    $box = Join-Path $outRoot $c.n
    [void](New-Item -ItemType Directory -Path $box -Force)
    Copy-Item -LiteralPath (Join-Path $fx 'ops') -Destination $box -Recurse
    $boxOps = Join-Path $box 'ops'
    $inName = 'brief.md'
    if ($c.ContainsKey('in')) { $inName = $c.in }
    $brief = Join-Path $box $inName
    Copy-Item -LiteralPath (Join-Path $fx 'sample-brief.md') -Destination $brief
    & $c.m $boxOps $brief

    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Checker, $brief, '-Ops', $boxOps)
    $emit = $c.ContainsKey('emit')
    $worker = Join-Path $box ([System.IO.Path]::GetFileNameWithoutExtension($inName) + '.worker.md')
    if ($emit) { $argList += @('-EmitWorkerPath', $worker) } else { $argList += '-NoEmit' }
    $r = Invoke-Hidden $Engine $argList
    $outLines = @($r.Out -split "`r?`n" | Where-Object { $_ -ne '' })
    $reasonCount = @($outLines | Where-Object { $_ -match '^ - ' }).Count
    $ok = ($r.Exit -eq $c.exit) -and ($r.Out -match $c.rx) -and ($reasonCount -eq $c.reasons) -and (-not $r.Err.Trim())
    $extra = ''
    if ($emit -and $ok -and $c.exit -ne 0) {
        # a refused emit run must not write a worker file
        if (Test-Path -LiteralPath $worker) { $ok = $false; $extra = 'worker written on a refused input' }
        else { $extra = 'worker: not written' }
    } elseif ($emit -and $ok) {
        if (-not (Test-Path -LiteralPath $worker)) { $ok = $false; $extra = 'worker file missing' }
        else {
            $w = Read-Text $worker
            $hdrOk = $w -match '(?m)^# BRIEF v5 \| demo-lane-t1 \| turn 1 \| FIX\r?\n> Issued: \d{4}-\d{2}-\d{2} \d{2}:\d{2} Europe/Sofia \(CANON OK\)'
            $noComment = $w.IndexOf('AUTHOR-ONLY', [System.StringComparison]::Ordinal) -lt 0
            $pruned = ($w -notmatch '(?m)^- REVIEW:') -and ($w -notmatch '(?m)^- DEPLOY:') -and ($w -notmatch '(?m)^- Project: none')
            $extra = "worker: stamp=$hdrOk comments-stripped=$noComment rows-pruned=$pruned"
            if (-not ($hdrOk -and $noComment -and $pruned)) { $ok = $false }
        }
    }
    if (-not $ok) { $failed++ }
    $verdict = 'FAIL'
    if ($ok) { $verdict = 'PASS' }
    $log.Add("[$($c.n)] $verdict | exit=$($r.Exit) (want $($c.exit)) | reasons=$reasonCount (want $($c.reasons)) $extra")
    foreach ($l in $outLines) { $log.Add("    $l") }
    if ($r.Err.Trim()) { $log.Add("    STDERR: $($r.Err.Trim())") }
}
$log.Add("SUMMARY engine=$Engine cases=$($cases.Count) failed=$failed")
Write-Text (Join-Path $outRoot 'results.txt') (($log -join "`r`n") + "`r`n")
$log | ForEach-Object { Write-Output $_ }
if ($failed -gt 0) { exit 1 }
exit 0
