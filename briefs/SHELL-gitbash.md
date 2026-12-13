# SHELL-gitbash -- your exec shell is Git Bash

Linked from Section 5 of a BRIEF v5. Each rule names the failure it prevents. Measured facts carry the date they were measured. The lane scripts are PowerShell: you call them, you do not type PowerShell into bash.

## 1. First command of the lane: shell probe

Run exactly this line, before anything else:

    echo "probe %CD% $0 $PSEdition"

| What it prints (measured 2026-12-07) | Your shell | Read |
|---|---|---|
| `probe %CD% /usr/bin/bash` | Git Bash | this file |
| `probe %CD%  Desktop` | Windows PowerShell 5.1 | `<OPS>\briefs\SHELL-ps51.md` |
| `probe %CD%  Core` | PowerShell 7 (pwsh) | `<OPS>\briefs\SHELL-ps51.md` |
| `"probe C:\some\folder $0 $PSEdition"` (quotes kept, folder filled in) | cmd.exe | `<OPS>\briefs\SHELL-cmd.md` |

- Write the shell you got in the first `PROGRESS.log` line.
- If the probe disagrees with the brief's "Your exec shell" (Devin varies per session), follow the probe's file and write one line `ENV-GAP: exec shell was <probe result>, MACHINE.json says <brief value>` in `HANDOFF.md`.

## 2. Rules (every command, no exceptions)

1. **Literal text goes in SINGLE quotes.** Bash expands `$_`, `$name`, `$(...)` and backticks inside DOUBLE quotes before any program sees them (measured 2026-12-07: `echo "underscore=[$_]"` printed the previous command's last argument). This is how a PowerShell `$_` turns into garbage.
2. **Never `powershell -Command "..."` with a `$` inside the double quotes.** Write the PowerShell into `<LANE>\scripts\<name>.ps1` (your file tool, or a heredoc with a QUOTED delimiter: `cat > '<LANE>\scripts\x.ps1' <<'PS1'`), then run `powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File '<LANE>\scripts\<name>.ps1' -Param 'value'`. Pass paths as parameters. That `.ps1` then follows `SHELL-ps51.md` rules 1-4 and 9.
3. **Slash switches become paths.** Git Bash rewrites `/c` into a drive path for Windows programs (measured 2026-12-07: `cmd /c echo hi` opened an interactive cmd instead of running `echo`). Double the slash: `cmd //c ...`, `taskkill //T //F //PID <n>`; or prefix that one command with `MSYS_NO_PATHCONV=1` (measured 2026-12-07: works).
4. **Windows paths in single quotes, every time.** Unquoted, bash eats the backslashes (`C:\lab` becomes `C:lab`). Never end a quoted path with a backslash.
5. **The bash cwd may reset between tool calls** (Claude Code). Use absolute paths and `git -C '<path>'`; never rely on an earlier `cd`.
6. **Log line:** `echo "[<lane>] $(date +%H:%M) DONE item N: text" >> '<LANE>\PROGRESS.log'` (measured 2026-12-07: Git Bash `date` printed the same local time as `Get-Date`, zone FLEST; the append to a single-quoted Windows path worked). ASCII text only.
7. **Git:** `git -C '<path>' --no-pager status --short` (status takes NO `--no-color` / `--no-ext-diff`: measured 2026-12-07, both exit 129). `diff` / `log` / `show`: `git -C '<path>' --no-pager <cmd> --no-ext-diff --no-color` (a lane's `git diff` crashed on an empty `diff.external`, proposal section 1).
8. **Search:** `rg -n 'pattern' -g '*.mjs' .`, glob always quoted so the command means the same in every shell; no look-ahead or look-behind.
9. **Lane scripts** (`lane-init`, `lane-test`, `lane-snap`, `lane-verify`, `lane-run`): `powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File 'C:\...\scripts\lane-test.ps1' -Lane '<id>' ...`, every argument single-quoted. Never through `-Command`.
10. **Anything over 2 minutes runs through `lane-run.ps1`** and you poll its exit file. A tool timeout or SIGTERM otherwise kills the run and the exit code is lost (proposal section 1, 32 incidents).
