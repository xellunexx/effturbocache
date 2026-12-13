# SHELL-cmd -- your exec shell is cmd.exe

Linked from Section 5 of a BRIEF v5. Each rule names the failure it prevents. Measured facts carry the date they were measured. The lane scripts are PowerShell: you call them with `-File`, you do not type PowerShell into cmd.

## 1. First command of the lane: shell probe

Run exactly this line, before anything else:

    echo "probe %CD% $0 $PSEdition"

| What it prints (measured 2026-12-07) | Your shell | Read |
|---|---|---|
| `"probe C:\some\folder $0 $PSEdition"` (quotes kept, folder filled in) | cmd.exe | this file |
| `probe %CD% /usr/bin/bash` | Git Bash | `<OPS>\briefs\SHELL-gitbash.md` |
| `probe %CD%  Desktop` | Windows PowerShell 5.1 | `<OPS>\briefs\SHELL-ps51.md` |
| `probe %CD%  Core` | PowerShell 7 (pwsh) | `<OPS>\briefs\SHELL-ps51.md` |

- Write the shell you got in the first `PROGRESS.log` line.
- If the probe disagrees with the brief's "Your exec shell" (Devin varies per session), follow the probe's file and write one line `ENV-GAP: exec shell was <probe result>, MACHINE.json says <brief value>` in `HANDOFF.md`.

## 2. Rules (every command, no exceptions)

1. **Only double quotes group an argument.** Single quotes are ordinary characters in cmd (measured 2026-12-07: `echo 'a b'` printed `'a b'`), so `'C:\x y'` reaches the program with the quotes and split at the space.
2. **`%NAME%` expands everywhere, also inside double quotes** (measured 2026-12-07: the probe's `%CD%` printed the folder). Text that must keep a literal `%` goes into a file, not onto the command line.
3. **`&`, `|`, `<`, `>`, `^` outside double quotes are operators.** An unquoted `|` in an argument pipes into a program you did not mean to run.
4. **No nested quotes.** `powershell -Command "... "x" ..."` breaks at the inner quote. Write `<LANE>\scripts\<name>.ps1` (your file tool) and run `powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "<LANE>\scripts\<name>.ps1" -Param "value"`. That `.ps1` follows `SHELL-ps51.md` rules 1-4 and 9.
5. **Paths in double quotes; never a backslash right before the closing quote.** `"C:\dir\"` reaches a native program as `C:\dir"` and swallows the next argument.
6. **Log line through a script, not `echo`.** `%TIME%` is locale-formatted with a leading space before 10:00 (measured 2026-12-07: `[ 5:52:43.16]`). Write once `<LANE>\scripts\log.ps1` containing `param([string]$Msg) Add-Content -LiteralPath '<LANE>\PROGRESS.log' -Value ('[<lane>] ' + (Get-Date -Format HH:mm) + ' ' + $Msg)`, then call `powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "<LANE>\scripts\log.ps1" -Msg "DONE item N: text"`. ASCII text only.
7. **Read non-ASCII results from files, not from the console.** The console code page depends on the launcher (measured 2026-12-07: 65001 in a cmd started from pwsh; MACHINE.json `traps.codepage_console` records the default).
8. **Git:** `git -C "<path>" --no-pager status --short` (status takes NO `--no-color` / `--no-ext-diff`: measured 2026-12-07, both exit 129). `diff` / `log` / `show`: `git -C "<path>" --no-pager <cmd> --no-ext-diff --no-color` (a lane's `git diff` crashed on an empty `diff.external`, proposal section 1).
9. **Search:** `rg -n "pattern" -g "*.mjs" .`. Never a wildcard file argument (`rg -n x *.mjs` fails with os error 123: cmd does not expand it). No look-ahead or look-behind.
10. **Lane scripts:** `powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\...\scripts\lane-test.ps1" -Lane "<id>" ...`, every argument double-quoted. Never through `-Command`.
11. **Anything over 2 minutes runs through `lane-run.ps1`** and you poll its exit file. A tool timeout otherwise kills the run and the exit code is lost.
