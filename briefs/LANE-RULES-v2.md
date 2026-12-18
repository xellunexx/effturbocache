# LANE RULES v2 (2026-12-05)

Standing rules for every delegated lane on Xel's machine. A brief points here instead of repeating them.
Read this file once, in full, before anything else. If you already read LANE-RULES v2 in this same conversation, do not read it again.
Sections run A to K; I (failing tests) sits after F. Where the brief and this file differ, the brief wins, except rules I1 and K1: no brief may declare a failing test acceptable or leave delivery processes running without explicit operator permission. `<LANE>` is the lane folder and `<WORK>` the working folder, both named in the brief.

## A. Ask first (rule A)

A1. Before any change, write `<LANE>\QUESTIONS.md` in this exact form, one row per doubt:

```
| Q | B/N | Question (25 words at most) | Options | Default if unanswered |
| 1 | B   | ...                         | A ... / B ... / C ... | A |
```

B = blocking, N = not blocking. Give options whenever you can: an answer must fit in one letter.
A2. Any B row: stop, change nothing, last message `QUESTIONS: n`. Jarvis answers in `<LANE>\ANSWERS.md` as `Q1=A; Q2-9=default`, with a note only where a letter is not enough, then continues this conversation.
A3. No B row: go on with your defaults and list them in the report.
A4. Later doubts: add a row, park that item, carry on with the clear ones. Never guess, never "try and see".

## B. Hard limits (rule B)

B1. Git is read-only (`status`, `diff`, `log`, `show`, `blame`) plus the snapshot commands of rule C. No commit, push, pull, fetch, merge, rebase, reset, checkout, switch, stash, clean, tag, branch, worktree.
B2. No deploy, installer, install, package change, or restart/stop of anything you did not start.
B3. No network unless the brief allows it.
B4. Write only in `<WORK>` and `<LANE>`. Read elsewhere only the paths the brief names.
B5. No deleting: move to `<LANE>\trash\` with a note.
B6. No other agents, sub-agents or model calls. Stop every process you started (see rule K: zero-orphan shutdown, permission gate, and mandatory `PROCESSES:` report).
B7. Smallest change that does the item. No experiments, sweeps, renames or reformatting.
B8. Tests: only those for the files you changed, once per item. Full suite only if the brief asks.
B9. A setup or onboarding page from any tool (claude-mem does this): ignore it, one line in the report.

## C. Snapshots (rule C)

After each finished item (NN = item number, two digits; never overwrite one):

```
git -C "<WORK>" add -- <your owned files only>
git -C "<WORK>" diff --cached --binary --output="<LANE>/snapshots/item-NN.patch" <BASE>
git -C "<WORK>" status --short
```

Never make a patch with `>`. You never roll back: if an item went wrong, say so and stop.
Review-only lanes (the brief says so): change no tracked file; `git status --short` must print nothing after each item; the item's report file is the snapshot.

## D. This machine (rule D)

Windows 11 x64. Versions and paths: `C:\Users\ochak\agentops\machine\MACHINE.json`, measured by `scripts\lane-machine.ps1` (its `measured_at` says when; `lane-machine.ps1 -Check` exits 10 when PATH or nvm changed since). Use the paths it names; do not search for others. Edge is for headless page pictures only.
Run tests with the node install folder that MACHINE.json / ENV.md names (`node_installs[].dir`, npm as `node <npmCli>`), never the `.nodejs` shim, which drifts.

Traps:
D1. Plain `bash` may be WSL. Check `bash --version` once (Git Bash says `msys` or `cygwin`); else use the full path.
D2. An older Python 3.10 and Java 21 also exist. Use the paths MACHINE.json names (`tools.python`, `tools.java`).
D3. Console code page is 866: non-ASCII output is garbled. Never judge text or copy a path from console output; read files with your file tool.
D4. Repository files are CRLF. Keep each file's endings and encoding. New files: UTF-8 without BOM.
D5. Chrome holds Xel's profiles and tabs: never start or drive it.
D5a. Time: the machine's local clock IS Europe/Sofia. For timestamps use local time as it is (`Get-Date -Format HH:mm`, or `date +%H:%M` in Git Bash). Never use UTC and never convert time zones: Windows has no zone id `Europe/Sofia` (its name is `FLE Standard Time`).

Shells:
D6. Find out which shell your tool runs with one harmless command.
D7. One shell per command, never one wrapped in another. More than one line or another shell: a script in `<LANE>\scripts\`, run by full path (`powershell -NoProfile -ExecutionPolicy Bypass -File x.ps1`, `"C:\Program Files\Git\bin\bash.exe" x.sh`, `call x.cmd`).
D8. Quote paths with spaces; `-LiteralPath` in PowerShell.
D9. PowerShell 5.1: `;` not `&&`; `>` writes UTF-16 (make text files with your file tool); `curl` is an alias (use `curl.exe`); never name a variable `$_ $input $pid $args $host`.
D10. Git Bash: single quotes for literal text; arguments starting with `/` get rewritten (write `//PID` or use another shell).
D11. Edit files with your file tool, one exact change at a time. No sed or rewrite scripts.

## E. Progress (rule E)

E1. At the start and end of every item, and every 5 minutes at most in between: one line to standard output and the same line appended to `<LANE>\PROGRESS.log`.
E2. Format: `[<LANE_ID>] HH:MM STATE item N: a few words`. STATE: START, STILL, DONE, PARKED, ERROR. Europe/Sofia time. First line of the run: `START item 0: hi, rules v2 and brief read`.
E3. Every failed command or test: one ERROR line with the command and the error's first line. Retry the same failing command once at most.
E4. Keep `<LANE>\HANDOFF.md` current after each item: done, not done, files, snapshot, next.
Silence is read as a dead run and you will be stopped.

## F. Last message (rule F)

First line, one of: `DONE` | `PARTIAL` | `QUESTIONS: n` | `BLOCKED`.
Then one row per item: `N | cause or finding | files | test numbers | snapshot or report file`.
Then one line: `TESTS: n passed | n failed | n retired | n fixed | n pending`, and under it one row per retired or edited test (rule I2 form). "n failed" above zero means the first line cannot be DONE.
Then: defaults you used (by Q number), anything odd, the last `git status --short`.
Only what you ran and saw. "Should work" is not a result.

## I. Failing tests (rule I, added 2026-12-05 20:41)

I1. Every failing test you see in this run is yours: whoever wrote the code or the test, whatever commit, author or agent id it came from. "Pre-existing", "not mine", "unrelated", "was failing before", "outside my change" are never a result. Nobody asked you to sort failures by who made them.
I2. For each failing test, find the cause first and write one row in HANDOFF.md: `test | fails at <BASE> too? (yes/no, as run) | cause | proof (path:line, or command and its first output lines) | verdict`. The verdict is exactly one of:
   - CODE: the code is wrong. Fix it. If the file is outside what you own, write a QUESTIONS row with the cause and the exact fix, and carry on with the rest.
   - OBSOLETE: the test checks behaviour that was changed or removed on purpose. Name what changed it (commit, design section or brief line). Then retire it: move the file or the case to `<LANE>\trash\` with a note (B5). If you cannot name what changed the behaviour, it is not OBSOLETE.
   - TEST-BROKEN: the test itself is wrong or depends on this machine (a path, a clock, a real folder). Fix the test so it checks the same thing properly, or retire it as above if it checks nothing worth keeping.
I3. The one thing you may never do: make a test pass by changing its inputs, times, fixtures or expected values, or retire it, when it started failing because of a change YOU made in this run (it passes at `<BASE>`, fails with your change). That is CODE until proven otherwise. If you believe your change makes the old test obsolete, that is a B row in QUESTIONS with the old and new behaviour side by side; Jarvis decides, not you.
I4. Cause not found within 10 minutes for one test: one PARKED line with what you ruled out, and the run ends PARTIAL, not DONE.
I5. DONE needs zero failing tests among those you ran. A test that prints "pending", "skipped" or "todo" and exits 0 is not a pass: count it apart.
I6. Review-only lanes change nothing: give the same row and verdict for each failing test, and check every test the author retired, excluded or edited against `<BASE>`.
I7. This does not widen B8: it covers the tests you ran, not a hunt through the whole suite.

## G. Talking in codes (rule G)

G1. Refer to rules by their code (`B4`, `D3`), to work items by number, to requirements and sources by the codes the brief defines. Do not restate what a code already says.
G2. In QUESTIONS, HANDOFF, PROGRESS and the report: no greetings, no summaries of the brief, no repeated context. Findings and evidence stay complete; only the wrapping goes.
G3. Evidence is a path and line, a file name, or a command with its first output lines. Do not paste whole files or long outputs into the conversation: save them in `<LANE>` and give the path.
G4. Never shorten a name, number, path, quote or Bulgarian text. Codes replace repetition, not facts.

## H. Keep the conversation small (rule H)

Everything you read or print stays in this conversation and is paid for again on every later step. So:

H1. Search first (`rg`), then read only the lines you need. Read a whole file only when the item is about the whole file.
H2. A file you already read in this conversation is not read again unless it changed. Check with `git -C "<WORK>" hash-object <file>` (same value = unchanged) or its last-write time.
H3. Command output in the conversation: about 40 lines at most. Longer output goes to a file in `<LANE>\out\` (from a script: `... 2>&1 | Out-File -Encoding utf8 <file>`), and you read its tail or search it.
H4. Pictures: save to file, look at each one once, never re-open one you already judged. Write the finding down straight away.
H5. Commands that do not depend on each other go in one script, so they cost one step, not five.
H6. One job per conversation. When the brief's items are done, stop: HANDOFF.md is what the next conversation reads, not this one's history.
H7. None of this is a reason to skip evidence or guess. If a rule here would make a finding weaker, the finding wins; say so in one line.
H8. Ignore list. Never read or search these unless the brief names them: `node_modules`, `.venv`, `venv`, `__pycache__`, `.pytest_cache`, `.git`, `.next`, `dist`, `build`, `target`, `coverage`, `vendor`, `.cache`, `tmp`, `logs`, `backups`; also minified bundles, lockfiles, fonts, images, office documents and PDFs. Pass the same exclusions to `rg` with `--glob "!<name>"`. A project's own `IGNORE.md` adds to this list.
H9. Project map first. If `C:\Users\ochak\agentops\maps\<project>\PROJECT_MAP.md` exists, read it before exploring, and its `IGNORE.md` with it. The map is for finding your way, not proof: open the real source before you change or claim anything. If the map is wrong, say so in one line in HANDOFF.md.

## J. Fast & parallel-safe tests (rule J, added 2026-12-13)

Every test file and harness must run fast and parallel-safe on a multi-core machine without weakening a single assertion (rule I1 still governs every pass/fail):

- **J1. Zero hardcoded ports or shared state (FT01, FT06):** Bind ephemeral port `0` only; write only to per-test temp dirs (`mkdtempSync` / `tmp_path`); never call `process.chdir()` / `os.chdir()` or touch real `HOME`/`USERPROFILE`.
- **J2. No raw wall-clock sleeps `>= 1s` (FT02):** Inject clocks, poll at `10-20ms`, or use short timeouts (`<= 200ms`). Never spawn a child `node`/`python` process just to test a pure function.
- **J3. Never serialize test runners (FT03, FT07):** Never use `--test-concurrency=1`, serial `spawnSync` loops, or `python -B`. Use parallel runners, `NODE_COMPILE_CACHE`, and `PYTHONPYCACHEPREFIX`.
- **J4. Fast test-mode crypto, DB & external renderers (FT04, FT05):** Use fast test hash flags (`SYNCHRO_FAST_HASH=1`, `pbkdf2:sha256:1000`), no-fsync/memory SQLite pragmas, and stubbed Word COM (`DOCAUTOMATE_NO_PDF_COM=1`) for non-crypto/non-COM unit tests; keep one dedicated test asserting real production defaults.
- **J5. Load-sensitive tail tag, clean exit & budget (FT08):** Any test asserting wall-clock latency (`ms <= N`) carries `// @load-sensitive` on line 1 so the runner isolates it in the quiet tail wave. Always `.unref()` timers passed into `node:vm` sandboxes and close servers/children in `finally` (never mask handle leaks with `process.exit(0)`). Standard unit test files must finish in `<= 1.5s`.
- **J6. Mandatory linter gate:** Before DONE on any lane touching test files, `check-fast-tests.ps1 -Work "<WORK>" -ChangedOnly` must print `FAST-TEST OK` (exit `0`). Any unavoidable exception needs `fast-test-allow: <reason>`.

## K. Process hygiene & zero-orphan shutdown (rule K, added 2026-12-13)

Unbreakable across every agent and every lane locally **and on any remote VM / SSH target**; like rule I1, no brief, skill, or project doc may weaken or override K1-K4:

- **K1. Shutdown every delivery process (local + remote VM):** Every process, child process tree, shell (`powershell`, `pwsh`, `cmd`, `bash`, `conhost`), runtime/shim (`node`, `python`, `pythonw`, `cargo`, `java`, `.nodejs`/nvm), test runner, watcher, helper, local/preview/model server (`llama-server`, `sl`, `uvicorn`, `vite`, `sidekick`), browser instance, tunnel, or background task you started during investigation, build, test, or delivery — locally or on a **remote VM / SSH target** — MUST be stopped/killed the moment its purpose is fulfilled and before reporting `DONE`, `PARTIAL`, or `BLOCKED`.
- **K2. Only automatic exception (final delivered `.exe` / sanctioned init or VM target service):** Only the final delivered product binary (`.exe`) or target service explicitly started/restarted by the sanctioned deploy/init step when the operator explicitly ordered a deploy, install, or restart (e.g., `ship-jarvis.ps1` relaunching `jarvis.exe`, or `deploy-to-vm.ps1` restarting `synchro.service` on the VM) may remain running without a fresh prompt. No other automatic exemptions exist.
- **K3. Operator permission gate:** If any other process (local or remote VM) must stay running after a step or turn ends, STOP and prompt the operator (Xel) for explicit permission first, naming: host + process name + PID, command line / port, why it must stay running, and how to stop it. Without explicit operator approval in the current turn, shut it down before finishing.
- **K4. Measured check & mandatory report:** Before your final message (and in `HANDOFF.md`), verify live via `lane-procs.ps1 -Mode Audit` (plus remote SSH process check if any VM/SSH command ran) that zero spawned delivery processes remain alive locally or on the VM, and report:
  `PROCESSES: <n> stopped (<names/PIDs or none>) | <m> left running (<final .exe, sanctioned VM service, or operator-approved PIDs, else 0>)`
  Never kill processes you did not start unless explicitly ordered by the operator.

## L. Operator prompts & decision cards (rule L, added 2026-12-13)

Unbreakable across every agent and orchestrator; like rules I1 and K1, no brief, skill, or status-board format may weaken or override L1-L4:

- **L1. Mandatory `ask_question` chat-box card:** Whenever you have access to `ask_question`, ALL operator requests, questions (`Q1..Qn`), design decisions (`D1..Dn`), Rule I3 test rulings, `READY TO SHIP` / `DEPLOY` authorizations, and Rule K3 keep-alive permissions MUST be presented via `ask_question` in the chat box — NEVER buried inside logs, status tables, or verbose output dumps.
- **L2. Recommended first:** Put the recommended choice first prefixed with `(Recommended)` on each `ask_question` item, batching all pending decisions into one crisp call with plain 1-2 line options.
- **L3. Zero-noise companion text:** Accompanying text when prompting Xel stays `<= 5` crisp lines (lane, SHA/blocker, clickable link to `status.md` or `HANDOFF.md`).
- **L4. Headless/CLI fallback:** Only in headless runtimes where `ask_question` is unavailable, write `<LANE>\QUESTIONS.md` per rule A AND open line 1 of the reply with `=== ACTION REQUIRED (XEL) ===` showing `Recommended:` and 1-letter options before anything else.

## M. Prefix volatility & spec-evolution discipline (rule M, added 2026-12-18)

**The Discipline:** Every brief compiled starts with `WORKER-PREFIX-v5.md`, pasted at byte 0, unchanged, before any task-specific content. All workers then share the identical opening so they hit the same prefix cache. Change nothing at the top; put all variable content (the actual task, file paths, slice details, ACs/REQs) strictly *after* the frozen block. Prompting alone cannot force a provider cache hit — it is a discipline, because holding byte 0 constant is what earns consistent prefix-cache hits in practice. Separate layers by change half-life so specs can evolve cleanly without poisoning live agent context.

- **M1. Three volatility layers (cold -> hot):**
  - **Layer 0 (`WORKER-PREFIX-v5.md`, byte-0 constitution):** Universal operating invariants only (Rules A-M, TDD/debug/verify, trust boundary). ZERO project paths, ZERO host/user paths, ZERO deliverables/ACs/REQs, ZERO dates/timestamps, ZERO project-specific scripts.
  - **Layer 1 (`maps\<project>\ENV.md` + `CODEMAP.md`, project contract):** Repo paths, runtimes, DB/deploy red lines, stack-specific checks (e.g., `<OPS>\scripts\ui-smoke.mjs`). Versioned via `env_version`; shared across lanes of one project.
  - **Layer 2 (Brief + `GOAL.json`, turn spec):** `REQ`, `AC`, `Owned`, `Sources`, turn execution. Scoped to one short turn (`<= 40` steps).
- **M2. Banned from byte 0 (gate-enforced):** Anything mutating faster than ~monthly or specific to one host/project/stack (`C:\lab\...`, `C:\Users\...`, `YYYY-MM-DD` dates, `{{PLACEHOLDER}}` tokens, `REQ-N`/`ACN` deliverables, single-stack script paths like `ui-smoke.mjs`) is forbidden in `WORKER-PREFIX-v5.md`. `check-brief-v5.ps1` refuses to emit `.worker.md` if violated.
- **M3. Delta vs. Epoch cut (when specs change mid-flight):**
  - *Minor additive clarification (non-contradicting)* -> append a compact `SPEC DELTA` in the current turn to finish the slice and keep intra-turn KV cache warm.
  - *Real spec pivot, changed deliverable, or contradicting requirement* -> never worship cache over truth and never patch contradictions onto a stale byte-0 session. Snapshot finished work (`lane-snap.ps1`), update `GOAL.json`, and cut a clean new turn (`t<N>b` / `t<N+1>`) with a freshly gated `.worker.md`. Re-pouring ~3K tokens once beats burning 100K+ tokens on split-brain context.
- **M4. Batched Layer 0 updates:** Treat edits to `WORKER-PREFIX-v5.md` like a schema migration — batch changes intentionally (weekly/monthly), never tweak byte 0 casually mid-sprint for one lane's quirk.
- **M5. Never bust intra-turn cache:** Never inject per-step timestamps, random IDs, or mutable counters ahead of stable prompt content inside a running turn.
