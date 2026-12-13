<#
.SYNOPSIS
    Static Test-Hygiene Linter (FT01-FT07): prevents slow, serial, or parallel-unsafe test files from entering any repo.

.DESCRIPTION
    Scans JS/TS (*.test.mjs, *.test.js, *.spec.ts) and Python (test_*.py) test files plus runner configs.
    Exits 0 (FAST-TEST OK) if clean, or 1 (FAST-TEST FAIL) listing exact file:line violations.
    To waive a specific justified line, place "fast-test-allow: <reason>" on that line (or the line immediately above).

.EXAMPLE
    powershell -NoProfile -NonInteractive -File .\check-fast-tests.ps1 -Paths "test\foo.test.mjs","tests\test_bar.py"
    powershell -NoProfile -NonInteractive -File .\check-fast-tests.ps1 -Work "C:\lab\infraerp\infraerp" -ChangedOnly
#>
param(
    [string[]]$Paths = @(),
    [string]$Work = '',
    [switch]$ChangedOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$targets = New-Object 'System.Collections.Generic.List[string]'

foreach ($p in $Paths) {
    if (-not $p) { continue }
    foreach ($part in ($p -split ',')) {
        $t = $part.Trim().Trim('"').Trim("'")
        if (-not $t) { continue }
        if (Test-Path -LiteralPath $t -PathType Container) {
            Get-ChildItem -LiteralPath $t -Recurse -File | Where-Object {
                $_.Name -match '\.(test|spec)\.(mjs|js|ts)$|^test_.*\.py$|^conftest\.py$|^run\.mjs$|^package\.json$' -and
                $_.FullName -notmatch '\\(node_modules|\.venv|venv|\.git|dist|build|coverage)\\'
            } | ForEach-Object { $targets.Add($_.FullName) }
        } elseif (Test-Path -LiteralPath $t -PathType Leaf) {
            $targets.Add((Resolve-Path -LiteralPath $t).Path)
        }
    }
}

if ($Work -and $ChangedOnly) {
    $st = & git -C $Work status --porcelain 2>$null
    foreach ($line in $st) {
        if (-not $line -or $line.Length -lt 4) { continue }
        $rel = $line.Substring(3).Trim()
        if ($rel -match ' -> ') { $rel = ($rel -split ' -> ')[-1] }
        $rel = $rel.Trim('"')
        $full = Join-Path $Work ($rel.Replace('/', '\'))
        if ((Test-Path -LiteralPath $full -PathType Leaf) -and
            ($rel -match '\.(test|spec)\.(mjs|js|ts)$|(^|/)test_[^/]+\.py$|(^|/)conftest\.py$|(^|/)test/run\.mjs$|(^|/)package\.json$')) {
            $targets.Add((Resolve-Path -LiteralPath $full).Path)
        }
    }
}

$uniqueTargets = @($targets | Select-Object -Unique)
if ($uniqueTargets.Count -eq 0) {
    Write-Output 'FAST-TEST OK | scanned=0 files (no matching test files)'
    exit 0
}

$violations = New-Object 'System.Collections.Generic.List[string]'

function Has-Waiver {
    param([string[]]$Lines, [int]$Idx)
    if ($Lines[$Idx] -match 'fast-test-allow:') { return $true }
    if ($Idx -gt 0 -and $Lines[$Idx - 1] -match 'fast-test-allow:') { return $true }
    return $false
}

foreach ($file in $uniqueTargets) {
    $name = [System.IO.Path]::GetFileName($file)
    $ext  = [System.IO.Path]::GetExtension($file).ToLowerInvariant()
    $lines = @(Get-Content -LiteralPath $file -Encoding UTF8)

    for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        $ln = $i + 1
        if (Has-Waiver -Lines $lines -Idx $i) { continue }

        # FT01: Hardcoded non-zero listen port in test files
        if ($ext -in @('.mjs', '.js', '.ts') -and $name -ne 'package.json') {
            if ($line -match '\.listen\(\s*[1-9]\d{2,4}\b') {
                $violations.Add("FT01 $file`:$ln | Hardcoded listen port (use .listen(0, '127.0.0.1'))")
            }
            # FT02: Wall-clock sleep >= 1000ms in test files (ignore child -e timers inside timeout kill tests only if waived)
            if ($line -match 'setTimeout\s*\([^,]+,\s*([1-9]\d{3,})\s*\)') {
                $violations.Add("FT02 $file`:$ln | Raw wall-clock sleep >= 1000ms ($($Matches[1])ms); inject clock, poll at 10ms, or use <=200ms timeout")
            }
            # FT03: Serial spawnSync loop inside test runner
            if ($name -eq 'run.mjs' -and $line -match '\bspawnSync\s*\(') {
                $violations.Add("FT03 $file`:$ln | Serial spawnSync in test runner (use async parallel worker pool)")
            }
            # FT04: Unparameterized scryptSync inside test files (no fast test N)
            if ($line -match 'scryptSync\s*\([^)]+\)' -and $line -notmatch '\bN\s*:') {
                $violations.Add("FT04 $file`:$ln | Production-cost scryptSync in test (use test fast-hash helper or pass { N: 1024 })")
            }
            # FT06: process.chdir mutates shared process state
            if ($line -match '\bprocess\.chdir\s*\(') {
                $violations.Add("FT06 $file`:$ln | process.chdir() breaks parallel/worker execution (pass explicit cwd instead)")
            }
            # FT08: Bare setInterval passed into node:vm sandbox or process.exit(0) masking an open handle hang
            if ($line -match 'createContext|runInNewContext|runInContext' -and $line -match '\bsetInterval\b' -and $line -notmatch 'unref') {
                $violations.Add("FT08 $file`:$ln | Bare setInterval in vm context leaks open timers and hangs Node (wrap with t.unref?.())")
            }
            if ($line -match '\bsetInterval\s*,' -and ($lines -join "`n") -match 'createContext|runInNewContext' -and $line -notmatch 'unref') {
                $violations.Add("FT08 $file`:$ln | Bare setInterval passed into vm sandbox leaks open timers (wrap with t.unref?.())")
            }
            if ($name -match '\.(test|spec)\.(mjs|js|ts)$' -and $line -match 'process\.exit\(\s*0\s*\)') {
                $violations.Add("FT08 $file`:$ln | process.exit(0) in test masks leaked timers/handles (close servers & .unref() intervals instead)")
            }
        }

        if ($name -eq 'package.json') {
            # FT03: Forced serial test concurrency
            if ($line -match '--test-concurrency\s*=\s*1\b') {
                $violations.Add("FT03 $file`:$ln | Hardcoded --test-concurrency=1 forces serial execution on 20-thread CPU")
            }
        }

        if ($ext -eq '.py') {
            # FT01: Hardcoded port in Python test server
            if ($line -match '\.run\([^)]*port\s*=\s*[1-9]\d{2,4}\b|HTTPServer\(\([^,]+,\s*[1-9]\d{2,4}\)') {
                $violations.Add("FT01 $file`:$ln | Hardcoded server port in Python test (use port=0)")
            }
            # FT02: time.sleep >= 1s
            if ($line -match '\btime\.sleep\(\s*([1-9]\d*(?:\.\d+)?)\s*\)') {
                $violations.Add("FT02 $file`:$ln | Raw time.sleep($($Matches[1])s) >= 1s; inject clock or poll at 0.01s")
            }
            # FT04: Production-cost werkzeug generate_password_hash without fast method in tests
            if ($line -match '\bgenerate_password_hash\s*\(' -and $line -notmatch 'method\s*=') {
                $violations.Add("FT04 $file`:$ln | Production-cost generate_password_hash() in test (pass method='pbkdf2:sha256:1000' or use fast fixture)")
            }
            # FT05: Unmocked Word COM / win32com in test files
            if ($line -match '\bwin32com\b|DispatchEx\(["'']Word\.Application') {
                $violations.Add("FT05 $file`:$ln | Live Word COM automation inside unit test (stub renderer or mark @pytest.mark.com + waive)")
            }
            # FT06: os.chdir breaks pytest-xdist / worker isolation
            if ($line -match '\bos\.chdir\s*\(') {
                $violations.Add("FT06 $file`:$ln | os.chdir() breaks parallel test execution (use tmp_path / monkeypatch.chdir)")
            }
        }
    }
}

if ($violations.Count -gt 0) {
    Write-Output "FAST-TEST FAIL | scanned=$($uniqueTargets.Count) | violations=$($violations.Count)"
    foreach ($v in $violations) { Write-Output " - $v" }
    Write-Output 'Fix violations or add an explicit justification comment: fast-test-allow: <reason>'
    exit 1
}

Write-Output "FAST-TEST OK | scanned=$($uniqueTargets.Count) files | violations=0"
exit 0
