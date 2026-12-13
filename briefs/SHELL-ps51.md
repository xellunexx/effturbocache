# SHELL-ps51 -- your exec shell is Windows PowerShell 5.1

Linked from Section 5 of a BRIEF v5. Each rule names the failure it prevents. Measured facts carry the date they were measured.

## 1. First command of the lane: shell probe

Run exactly this line, before anything else:

    echo "probe %CD% $0 $PSEdition"

| What it prints (measured 2026-12-07) | Your shell | Read |
|---|---|---|
| `probe %CD%  Desktop` | Windows PowerShell 5.1 | this file |
| `probe %CD%  Core` | PowerShell 7 (pwsh) | this file (the 5.1 limits still bind every `.ps1` you run with `powershell.exe`) |
| `probe %CD% /usr/bin/bash` | Git Bash | `<OPS>\briefs\SHELL-gitbash.md` |
| `"probe C:\some\folder $0 $PSEdition"` (quotes kept, folder filled in) | cmd.exe | `<OPS>\briefs\SHELL-cmd.md` |

- Write the shell you got in the first `PROGRESS.log` line.
- If the probe disagrees with the brief's "Your exec shell" (Devin varies per session), follow the probe's file and write one line `ENV-GAP: exec shell was <probe result>, MACHINE.json says <brief value>` in `HANDOFF.md`.

## 2. Rules (every command, no exceptions)

1. **No `??`, `?.`, ternary `a ? b : c`, `&&` or `||` chains.** 5.1 cannot parse them (measured 2026-12-07: `$null ?? 1` is a parse error under 5.1 and parses under 7). Chain with `;` and test `$LASTEXITCODE` with `if`.
2. **Non-ASCII text in a `.ps1` (Cyrillic, Bulgarian): save it UTF-8 WITH BOM, or run it with `pwsh`.** 5.1 reads a no-BOM `.ps1` as ANSI cp1251 (measured 2026-12-07: a no-BOM file with a 7-letter Cyrillic word gave `.Length` 14 under 5.1, 7 with a BOM; incident: a mutant script broke this way, proposal section 1). Best: keep `.ps1` files ASCII and read non-ASCII text from a data file with `-Encoding UTF8`.
3. **Never use automatic variable names for your own values:** `$_`, `$PSItem`, `$input`, `$args`, `$pid`, `$home`, `$HOME`, `$host`, `$error`, `$matches`, `$profile`, `$pwd`. Assignment fails or is silently replaced (measured 2026-12-07: `$pid = 5` -> "Cannot overwrite variable PID because it is read-only or constant").
4. **`>` and `Out-File` write UTF-16 LE in 5.1** (measured 2026-12-07: `'abc' > f` starts with bytes `FF FE 61 00`). Node, rg and git then see NUL bytes. Write files with `[IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding $false))`. Source files keep their existing encoding and line endings.
5. **`;` separates commands, not `&&`.** See rule 1.
6. **PowerShell syntax only.** No `cmd /c`, `printf`, `echo ... >>`, `$(date ...)`, `grep`, `head`, `tail`, `ls -la`, `cd /c/...`, `2>&1 | grep`. Each was a bash/cmd habit that killed a lane command in a PowerShell session (v4.2 shell rules).
7. **Paths in single quotes; never a backslash right before a closing quote.** A native program reads `\"` as an escaped quote and swallows the rest of the line.
8. **Never nest PowerShell inside cmd quotes or cmd inside PowerShell quotes.** Anything over one line or with nested quotes: write `<LANE>\scripts\<name>.ps1` and run it with `powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File '<LANE>\scripts\<name>.ps1' -Param 'value'`, passing paths as parameters.
9. **First line of every `.ps1` you write:** `$env:PSModuleAnalysisCachePath = '<psModuleAnalysisCachePath from STAGE.json>'`. Without it 5.1 writes its module cache outside the lane (false COLLISION, lane t3a; proposal 4.4).
10. **Log line:** `Add-Content -LiteralPath '<LANE>\PROGRESS.log' -Value "[<lane>] $(Get-Date -Format HH:mm) DONE item N: text"` (ASCII text only).
11. **Git:** `git -C '<path>' --no-pager status --short` (status takes NO `--no-color` / `--no-ext-diff`: measured 2026-12-07, both exit 129). `diff` / `log` / `show`: `git -C '<path>' --no-pager <cmd> --no-ext-diff --no-color` (a lane's `git diff` crashed on an empty `diff.external`, proposal section 1). Old code: `git -C '<WORK>' archive <sha> <dir> -o '<LANE>\out\old.tar'`, then `tar -xf`.
12. **Search:** `rg` or `Select-String`; no look-ahead or look-behind in patterns. Never pass a wildcard file argument to `rg` (`rg -n x *.mjs` fails with os error 123: PowerShell does not expand it). Use `rg -n x -g '*.mjs' .`.
13. **Anything over 2 minutes runs through `lane-run.ps1`** (Section 5 quick syntax) and you poll its exit file. A tool timeout otherwise kills the run and the exit code is lost.
