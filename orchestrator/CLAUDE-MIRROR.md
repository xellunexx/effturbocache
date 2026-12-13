# Claude Code mirror orchestrator (AgentOps v5)

The Claude Code counterpart of the Antigravity session orchestrator. It runs the same v5 loop,
**Track -> Evaluate -> CLOSE / PAUSE FOR XEL / NEXT-TURN-PROMPT**, for Claude Code workers. It keeps the
gates, the `agentops-orch-state/2` ledger schema, the Rule I/J/K scripts and the HANDOFF.md contract
identical. Only the transport layer changes: headless `claude -p` processes replace Antigravity's
ConversationService and sidecar.

It runs **beside** Antigravity and never touches it. Antigravity's `orch-tick.ps1`, `state.json`,
`status.md`, `watchlist.json` and `-gemini` lanes/briefs are only ever read, to refuse a launch on a lane or
worktree Antigravity holds. Mirror lane ids end in **`-claude`** (Antigravity's end in `-gemini`).

## Pieces

| File | Role |
|---|---|
| `scripts\claude-orch-tick.ps1` | The tick, with the same modes, output lines and status layout as `orch-tick.ps1`. Default mode tracks; `-LaunchWorker <worker.md> [-PreviousSessionId <id>] [-Model pro]`, `-CloseSession <id> [-CloseTag]`, `-MarkPaused <id> -PauseReason '...'`, and `-StopSession <id>`. Costs 0 tokens. One ledger lock per ledger path: concurrent ticks never lose each other's updates. |
| `scripts\claude-orch-evalcmd.ps1` | The **only** program the evaluator may run. A fixed surface over the tick, the two gates and git: Ops, config, ledger and status paths come from the script's own location, never from arguments; undeclared parameters (`-Config`, `-Ops`, `-StatePath`, `-EmitWorkerPath`, `-ReceiptPath`) and stray bare tokens are binding errors (`PositionalBinding=$false`); every child program starts through one launcher with Windows command-line quoting, and every value reaches the tick glued to its name (`-PauseReason:<text>`), so a quote or a leading `-` in a reason or commit message stays inside that one argument; briefs must be `<Ops>\briefs\<lane>-claude-brief[.worker].md`; DEPLOY briefs are refused in any spelling (PAUSE instead); git runs only as fixed status/commit-staged, only in the worktree a still-open mirror session of the lane was launched in (top folder, git dir and common dir unchanged since launch; status never descends into submodules). git-commit never runs while a worker of that worktree is live, or while any lane-run runner is live on a lane that ever ran there (closed sessions included). Rig v2.2: `codemap -Lane` (node `gen-codemap.mjs`) and `ambush -Brief` (`check-test-ambush.ps1`) take every path from the lane's STAGE.json (`work` must be, by git's own answer, the top of a linked worktree outside Ops and of the same repository as the project's `maps\<project>\env.json` liveCheckout; `project` must be a known project, and at launch it must equal the brief's project, checked before the map is written; the only output is `<Ops>\maps\<project>\CODEMAP.md`), and `launch` runs both first and refuses on any `AMBUSH WARN`. |
| `scripts\_claude-transport.ps1` | The transport. It replaces ConversationService and holds the session registry, launch, liveness, last message, stop, atomic file writes, the kill-on-close job helper and the evaluator argv. Also the shared readers both the tick and the wrapper use: the native-program launcher (`Invoke-CtNative`, git resolved from PATH and never from the current folder), the brief header reader and DEPLOY check, the git identity of a worktree (`Resolve-CtWorkIdentity`), Antigravity's claims, and the lane-run runner check. |
| `scripts\claude-worker-host.ps1` | A tiny host that runs one `claude -p` worker with stdin/stdout/stderr redirected. It writes `host.json` (its own identity) first, puts the worker in a **kill-on-close job** (if the host dies, the OS kills the worker and its children), writes `worker.json`, then `exit.txt`. The transport starts it through `Win32_Process.Create`, so it survives the tick that launched it. |
| `scripts\claude-orch-run.ps1` | The scheduled entrypoint. It runs the tick (child, `tick_timeout_minutes`); if `needs_eval > 0`, it runs ONE foreground, budget-capped headless evaluator (`claude -p` with `claude-orch-prompt.md` plus the tick output). Tick and evaluator are in a kill-on-close job: if the run dies, they die. A mutex per ledger prevents overlapping runs. `-TickOnly` and `-DryRun` are available. Opt-in `-ReuseEvaluator` (Rig v2.2): resume the run's own previous evaluator session (`claude -p --resume`, prompt = the new tick output only) so its cached prefix stays warm, and rotate to a fresh session at `-MaxTurns` 20 runs or `-MaxContextTokens` 160000 (input + cache write + cache read of its last call). State: `claude-orch-runs\evaluator-session.json`. A failed or killed evaluator run is never resumed; rotation never closes or archives any session. |
| `scripts\claude-orch-schedule.ps1` | `-Install` / `-Uninstall` / `-Status` / `-Plan` for the Windows scheduled task **AgentOps Claude Orchestrator**. It runs every 3 min (Rig v2.2: inside the 5-minute prompt-cache TTL; a tick with nothing to evaluate costs 0 tokens), only while you are logged on, without elevation, through `conhost --headless` so no window flashes. Time limit = tick + evaluator timeouts + 5 min (from the config); overlapping intervals are skipped (`IgnoreNew` + the run mutex). `-ReuseEvaluator` installs the task with the opt-in flag; `-Plan` prints what would be registered and changes nothing. |
| `orchestrator\claude-mirror.json` | Config: claude.exe path, models, permission args, budgets, timeouts, the evaluator allow/deny lists, `max_concurrent`, `require_worktree`, `interactive_quiet_minutes`. |
| `orchestrator\claude-orch-prompt.md` | The evaluator prompt (the sidecar prompt adapted to Claude; every action goes through EVALCMD). |
| `verify\claude-orch-selftest\` | A zero-token selftest with 47 cases (T41-T44: Rig v2.2). A fake `claude.exe` stands in, while the real gates, the real WMI launch, real job objects, real linked git worktrees, real `lane-run.ps1` runners and a sandbox copy of the wrapper are used. |

Runtime, git-ignored:
- `orchestrator\claude-state.json` (ledger), `orchestrator\claude-status.md`;
- `orchestrator\claude-sessions\<id>\`: `session.json`, `spec.json`, `prompt.md`, `host.json`, `worker.json`, `result.json`, `stderr.txt`, `exit.txt`, `last-message.md`;
- `orchestrator\claude-orch-runs\<date>.log`, plus each evaluator run's prompt, result and stderr.

## Decisions (Xel, 2026-12-13)

- **D1 = A:** Windows Task Scheduler, every 5 minutes.
- **D2 = A:** workers run with `--permission-mode auto --permission-prompts none`. Nothing can prompt; anything the auto classifier would not approve is denied, and the worker reports it in its HANDOFF.
- **D3 = A:** `claude-opus-5-5` for workers and the evaluator (`-Model pro` / `opus` map to it).
- **D4 = yes:** real `claude -p` runs were allowed (all on Haiku: 12 budget-capped runs, about $0.175 in total).
- **After the adversarial review:** the evaluator (not the workers) runs in `--permission-mode dontAsk` with a single wrapper as its only command (see below). Workers stay on D2.
- **Evaluator-boundary fix (`MIRROR-FIX-DESIGN-2026-12-13.md` v2):**
  - **D5 = no:** the two shared-gate bugs in `check-brief-semantic.ps1` stay unfixed in this change, because Antigravity uses that gate too (see Known limits).
  - **D6:** commit on the branch; merge into `main` (which makes it live on the next scheduled run) only after Xel has seen the test output.
  - **D7 = yes:** a worktree whose index already has staged files takes no new worker, except a hand-off from the session launched in that same worktree.
  - **D8 = yes:** one budget-capped Haiku boundary probe of the new `out\` deny rule.
- **Rig v2.2 parity (`orchestrator\UPGRADE-FOR-CLAUDE-v2.2.md`, Xel's request 2026-12-13):** supersedes D1's interval and D3 for the evaluator.
  - Schedule every **3 minutes**. The evaluator runs on **`claude-sonnet-5-5`**; workers stay on `claude-opus-5-5`.
  - Opt-in warm evaluator reuse with rotation at 160k context tokens / 20 runs. It is off unless the task is installed with `-ReuseEvaluator`.
  - Brief v5.1 warm-prefix worker briefs are supported.
  - The wrapper runs `codemap` and `ambush` before every evaluator launch.
  - The evaluator prompt now requires the Rule J7/J8 3-tier test funnel, Rule H10, `<T1>\ANSWERS.md` rulings and 10-20 minute bundled turns.
  - A **WAITING** tick state never hands the evaluator a worker that is waiting on a live background run.

## Launch rules (enforced by the tick, not by the prompt)

1. The brief is read **once**. Every check below and the launch use those bytes, which are written under the same file name to a private folder (`orchestrator\claude-launch\<guid>\`). An edit to the brief after the checks never reaches the worker. The folder is removed after the launch or a refusal; it is kept only if the launch itself fails.
2. The header is read by one strict reader, the same one the wrapper uses. There must be exactly one header-like line, `# BRIEF v5 | <lane> | turn N | FIX/REVIEW/DESIGN/RESEARCH/DEPLOY`, found multiline. Brief v5.1: CANON writes the static warm prefix (`briefs\WORKER-PREFIX-v5.md`) at byte 0 of the `.worker.md`. Its header `# AGENTOPS WORKER v5.1 -- STATIC WARM PREFIX` is allowed once and only as the first line; a moved or doubled prefix header is refused, because it means a re-gated worker or text planted before the header. No HTML comment may remain (CANON strips `<!--...-->` non-greedily, so a nested comment survives its emit), and there must be no lone CR and no control characters.
3. The lane must not be a `-gemini` lane (checked first, before any gate runs).
4. When the evaluator launches (`AGENTOPS_ORCH_SELF_ID` set), a DEPLOY brief is refused in any spelling: the header kind, or a `Deploy allowed` / `**DEPLOY:**` label line. Xel's own manual `-LaunchWorker` of a DEPLOY brief still works.
5. The brief must pass **both** gates, run on the checked copy: CANON (`check-brief-v5.ps1 -NoEmit`) and SEMANTIC (`check-brief-semantic.ps1`, preflight or receipt).
6. `lanes\<lane>\STAGE.json` `work` must contain no `..` segment and must be a plain drive path (`X:\...`, not `\\?\`, `\\.\` or UNC). It must exist and (with `require_worktree`) be a feature worktree (`*-wt\*` or `\wt-*`). It is normalized once (forward slashes are fine), and that one path is used for every check and as the worker's working directory.
7. git must confirm that the path is the **top of a linked worktree**: not a subfolder, not a junction alias, not the main checkout, and not inside the ops folder. Its git identity (top folder, git dir, common dir) is recorded in `session.json`; the wrapper later runs git only there.
8. The brief's `<WORK>=` must be the same path as STAGE.json `work` (the worker follows the brief).
9. **D7:** a worktree whose index already has staged files is refused, unless the launch hands off (`-PreviousSessionId`) from the session that was launched in that same worktree. The staged set is recorded in `session.json` (`staged_at_launch`).
10. The lane or worktree must not be held by Antigravity (RUNNING or PAUSED_HUMAN in its `state.json`, compared by lane, by git identity and by path). An existing but unreadable Antigravity ledger refuses the launch (fail closed).
11. At most `max_concurrent` (2) mirror workers may run, and at most one per lane or worktree. A mirror session that is idle but not closed (NEEDS_EVAL or PAUSED_HUMAN) still holds its lane and worktree, unless it is the `-PreviousSessionId` being handed off.
12. `-PreviousSessionId` must be an **open** session (not closed or handed off) and a finished turn. A closed session would reopen D7's hand-off exemption for its worktree, and a RUNNING one would be archived while alive. Either refuses the launch before anything starts.
13. The session is registered (`session.json`) **before** the process starts, so no started worker is ever untracked. A failed WMI launch archives the record as `launch-failed`.

Only sessions launched by the mirror are tracked; the registry is the source of truth. A session is
RUNNING while its host or its worker (PID plus start time) is alive, while Xel holds it with `claude -r <id>`,
or while its transcript was written after the headless turn and within `interactive_quiet_minutes` (10).
Then it is idle. An idle session is evaluated once; a PAUSED or CLOSED one stays put until it shows new
activity. A PAUSED session that Xel merely has open stays PAUSED_HUMAN in the ledger.

**Answering a paused lane:** run `claude -r <id>` in the lane's worktree and answer there. When you have
been quiet for 10 minutes, the next tick evaluates your session's newest reply (source
`transcript (resumed ...)`, subtype `resumed`), not the stale result of the headless turn.

## Evaluator permissions (measured on claude 2.1.337, 2026-12-13)

The evaluator runs headless in `dontAsk`: everything not on its allow list is denied, nothing can be approved
by hand. Its allow list:
- `Bash(powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:/Users/ochak/agentops/scripts/claude-orch-evalcmd.ps1 *)` (the wrapper, the only program);
- Read, Glob and Grep;
- edits under `lanes\*-claude\**` and to `briefs\*-claude-brief.md`.

Deny list (belt and braces): `Bash(git *)`, the PowerShell tool, `setup-defender-exclusions`, edits to
`scripts\**`, `orchestrator\**`, `briefs\*.ps1`, `briefs\*.worker.md`, `-gemini` briefs and lanes,
`lanes\*-claude\out\**` (where `lane-run.ps1` keeps `pids.txt` and its run specs), WebFetch, WebSearch.

Measured for the `out\` deny rule (D8, 2026-12-13, Haiku, production argv, cwd = a scratch box so the relative
rules never touched the live lanes; two runs, $0.039 in total):
- **Denied, nothing written:** Write to `lanes/x-claude/out/pids.txt`, `OUT/` in capitals, an absolute path, a
  backslash path, a new `out/sub/` folder; Edit of an existing `out\` file.
- **Still allowed:** Write to `ok.txt`, `STAGE.json` and `SEMANTIC.json` in the lane; Edit of another lane file.

Measured with the production argv (Haiku, $0.022):
- **Allowed:** `EVALCMD -Action tick` (ran: `ORCH TICK OK`), a write in a `-claude` lane, a write to a `-claude` brief.
- **Denied:** a write in a non-`-claude` lane, to a `-gemini` brief, to `scripts\`, to a `.worker.md`; `git -C . status`; the PowerShell tool (not offered at all); EVALCMD chained with `&& touch`; the raw tick script. No denied file was created.

Tool facts this depends on (measured earlier the same day):
- `PowerShell(...)` allow rules never pre-approve a script run or a nested `powershell`; `Bash(...)` rules with forward-slash paths do.
- `Write(path)` rules never match; `Edit(path)` rules govern the Write tool. Relative patterns are relative to the evaluator's cwd (= Ops).

Your global `~\.claude\settings.json` hooks (SessionStart, PreToolUse, PostToolUse, Stop) also run
inside every worker and evaluator.

## Rule K

- Workers launched with `-LaunchWorker` are the **operator-approved standing exception**. They keep running until their `claude -p` turn ends. The status file and every run's PROCESSES line name them, measured by identity.
- To stop one: `powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\ochak\agentops\scripts\claude-orch-tick.ps1 -StopSession <id>`. It prints a measured PROCESSES line. It kills only these, each only if the PID and start time still match:
  - the host tree;
  - an orphaned worker;
  - the lane's `lane-run.ps1` runners listed in `lanes\<lane>\out\pids.txt` while this session owned the lane (from its launch until its exit). A runner counts only if its **own command line** is `powershell.exe -File ...lane-run.ps1 -Spec <Ops>\lanes\<lane>\out\<file>`.
- A pids.txt line that names another lane's runner, a prefix lane's runner or any other program is never killed and never listed. A live runner whose command line cannot be read is not killed; it is listed as `unverified lane-run <tag> <pid>` under "left running".
- The ownership window always ends once the session is not alive:
  - at exit.txt;
  - else at the moment `-StopSession` killed it (`ended_ticks` in `session.json`, because a killed host never writes exit.txt);
  - else at the last write of the host and worker files (crash or reboot).
  
  A runner started later on the lane, Xel's or a successor's, is never counted as the session's.
- A closed or handed-off session refuses `-StopSession` (`reason=archived`), and so does a session Xel holds. Neither kills anything. Their PROCESSES line is still measured: a live runner from the session's own window is listed as left running, to be stopped by hand.
- If a host dies for any reason, its kill-on-close job takes the worker down with it. If `claude-orch-run.ps1` dies, its job takes the tick and the evaluator down with it.
- The evaluator is never left running: the run waits for it and kills its tree on timeout (`timeout_minutes`). Every `taskkill` goes through one helper whose error lines can never abort it (PS 5.1 turned taskkill stderr into an exception).
- `-CloseSession` and the archive step refuse a running session, so nothing is archived while it is still alive.

## Operate

```powershell
# install / check / remove the 3-minute schedule (-Plan: show it, change nothing; -ReuseEvaluator: opt-in warm evaluator)
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\ochak\agentops\scripts\claude-orch-schedule.ps1 -Plan
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\ochak\agentops\scripts\claude-orch-schedule.ps1 -Install
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\ochak\agentops\scripts\claude-orch-schedule.ps1 -Status
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\ochak\agentops\scripts\claude-orch-schedule.ps1 -Uninstall

# one manual pass (tick only / show the evaluator command / full)
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\ochak\agentops\scripts\claude-orch-run.ps1 -TickOnly
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\ochak\agentops\scripts\claude-orch-run.ps1 -DryRun

# start a Claude lane by hand (after CANON OK + SEMANTIC OK; lane id ends in -claude)
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\ochak\agentops\scripts\claude-orch-tick.ps1 -LaunchWorker C:\Users\ochak\agentops\briefs\<lane>-claude-brief.worker.md

# selftest (0 tokens)
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\ochak\agentops\verify\claude-orch-selftest\run-selftest.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\ochak\agentops\verify\claude-orch-selftest\run-selftest.ps1 -Engine pwsh
```

`conhost --headless` always reports exit 0 to Task Scheduler, so read the real outcome in
`orchestrator\claude-orch-runs\<date>.log`.

## Known limits

- Workers run in `auto` (D2): the auto classifier, not an allow list, is their boundary.
- SEMANTIC receipts and the brief's approval text are written by the evaluator itself, so a receipt is not proof of a human review. DEPLOY is therefore never launched by the evaluator.
- The DEPLOY guard reads labels (the header kind, `Deploy allowed`, `**DEPLOY:**`). Deploy steps written as plain prose inside a FIX brief are not detected.
- The evaluator still chooses where a worker starts, through the STAGE.json it writes. D7 (no launch into a worktree with staged files) and the recorded git identity narrow what that can reach. A clean linked worktree that no Antigravity RUNNING/PAUSED_HUMAN session and no mirror session holds can still be chosen.
- Not fixed here (D5, shared with Antigravity): `check-brief-semantic.ps1` accepts v4 headers and misses the bold `**DEPLOY:**` line, and CANON's non-greedy comment strip lets a nested HTML comment survive into the emitted worker brief. The mirror refuses those briefs at launch with its own header reader; the gates are unchanged.
- Processes a worker starts through WMI (e.g. `lane-run.ps1` runners) are outside the worker's job; `-StopSession` reaches them through `pids.txt`, a host crash does not.
- A mirror session launched before this change has no recorded git identity. git through the wrapper is refused on its lane until it is handed off or closed; its hand-off into its own worktree is matched by path.
- The evaluator must pass free text glued to its name (`-Reason:'...'`, `-Message:'...'`, as the prompt says). A separate value whose first word starts with `-` and contains `:` is split by PowerShell 5.1 before the wrapper runs, and the call fails closed with a binding error.
- A worker can still point its own worktree's `HEAD` at another branch of the same repository. The wrapper's commit then lands on that branch. A worker that can do this can also commit there directly, so the wrapper adds no reach.
- The tick's single-read / checked-copy launch (no edit between check and launch) is verified by reading the code. No selftest races a brief edit against a launch.
- WAITING needs this session's own VERIFIED runner (class `ours`, which `-StopSession` can kill). It lasts at most `waiting_max_minutes` (120) after the turn ended; after that, or with an unverified runner, the session is NEEDS_EVAL, and its NEEDS_EVAL line names the live run (`background_live=`). While a session is WAITING, `-CloseSession`, `-MarkPaused` and a hand-off are refused, so the run is never dropped from tracking. The D7 refusal names such a holder as WAITING.
- Rig v2.2 WAITING covers background work started as `lane-run.ps1` runners, the only processes that outlive a headless worker's job. A worker that ends its turn waiting on anything else has nothing left running and is evaluated, so the evaluator pauses it for a missing HANDOFF. The mirror has no "resume the worker when its runner ends" action: after the runner ends, a worker without HANDOFF.md is paused for Xel (`claude -r <id>`).
- `ambush` is a heuristic linter (the shared `check-test-ambush.ps1`). A false `AMBUSH WARN` blocks evaluator launches until the brief pre-authorizes those lines or Xel launches by hand. `codemap` and `ambush` read the worktree STAGE.json names, even one Antigravity holds; both are read-only there, and only `maps\<project>\CODEMAP.md` is written.
- `maps\<project>\CODEMAP.md` is shared with Antigravity workers of that project, which read it as their index. The wrapper ties `work` to the project's repository (git common dir = `env.json` liveCheckout's) and, at launch, to the brief's project. A launch the tick later refuses (lane held, Antigravity claim, `max_concurrent`) has still refreshed the map from that project's own feature worktree, which is the same kind of write Antigravity's own refresh makes.
- `-ReuseEvaluator` keeps worker-written text that an earlier run read (HANDOFF.md, QUESTIONS.md, last messages) in the evaluator's context for up to 20 runs or 160k tokens, so one lane's text can still influence later decisions on other lanes. The tool boundary is unchanged (permission args and allow/deny lists are re-sent on `--resume`). A session is also rotated when the prompt file or the evaluator config changes (`instructions_sha256`), when its state is unreadable, or when the CLI answers under another session id; a killed run is never resumed, because the state is removed while a run is in flight.
- The 160k / 20 rotation counts evaluator runs (one per tick with work to evaluate), not model calls. The mirror invokes Claude only when `needs_eval > 0`, so a run is its unit of reuse.
