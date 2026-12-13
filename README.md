# EffTurboCache — AgentOps Control Plane for AI Coding Agents

> **Treat AI coding agents like a disciplined production rig, not a slot machine.**  
> Warm-cache compiled briefs · 3-tier `TurboKit` test funnel · `0`-token codemaps · Auto-rotating 3-minute **Opera Conductor** orchestrator · Unbreakable **Rule K** zero-orphan process hygiene · Optional **Context Mode** + FTS5 local memory stack.

---

## Why EffTurboCache Exists

Left unguided, multi-turn AI coding agents burn most of their context window and wall-clock time on **four avoidable taxes**:

1. **Blind exploration:** Re-reading 40–80 full files per turn to locate functions and routes.
2. **Cold KV prefixes & prompt rot:** Varying instructions at byte `0` invalidate prompt caches; unrotated coordinators balloon past `490K` context tokens and trigger slow compactions.
3. **Full-suite test thrashing:** Re-running `1,000+` tests after every minor edit instead of testing only what changed and running the full battery once at closeout.
4. **Lost goals & leaked processes:** Workers stall silently mid-turn, skip unverified requirements at closeout, or leave headless browsers, dev servers, and remote SSH tunnels orphaned in the background.

**EffTurboCache** eliminates all four with deterministic pre-flight tooling, hard verification gates, and zero-dependency local scripts.

---

## Table of Contents

1. [Delegation Briefs v5.1 & Static Gate Chain](#1-delegation-briefs-v51--static-gate-chain)
2. [TurboKit (Rules J1–J8) & Zero-Dep Codemap](#2-turbokit-rules-j1j8--zero-dep-codemap)
3. [Turn-Per-Item Orchestration & Auto-Reprompt (`Opera Conductor`)](#3-turn-per-item-orchestration--auto-reprompt-opera-conductor)
4. [Context Mode & Local Memory Layer (`3-Layer Stack`)](#4-context-mode--local-memory-layer-3-layer-stack)
5. [Zero-Orphan Process Hygiene Policy (`Rule K`)](#5-zero-orphan-process-hygiene-policy-rule-k)
6. [Sanitized Example Brief & Goal Libretto](#6-sanitized-example-brief--goal-libretto)
7. [Measured Production Telemetry (Before & After per Tool)](#7-measured-production-telemetry-before--after-per-tool)
8. [Honest Engineering Assessment](#8-honest-engineering-assessment)
9. [Easy Packaging Blueprint (Open-Core / Skill Marketplace Ready)](#9-easy-packaging-blueprint-open-core--skill-marketplace-ready)
10. [Directory Layout & Quick Start](#10-directory-layout--quick-start)

---

## 1. Delegation Briefs v5.1 & Static Gate Chain

Every worker session launches from a compiled, immutable brief rather than an ad-hoc chat paragraph:

- **`briefs/DELEGATION-BRIEF-v5.template.md` + Rule 0 (Libretto Simplification):** Enforces exact repository ownership, `@line` source locators, explicit out-of-scope boundaries, observable Acceptance Criteria (`AC1..ACn`), and **Rule 0**:
  - When a client provides explicit technical specs, extract requirements 1-to-1 into `orchestrator/goals/<pipeline>.json`.
  - When no formal spec exists, the coordinator distills the goal into `3–8` concrete, verifiable `REQ-01..REQ-N` items before Turn 1 starts.
- **Byte-0 KV-Cache Prefix (`briefs/WORKER-PREFIX-v5.md` + `check-brief-v5.ps1`):** Compiles a source `.md` brief into `.worker.md`, strips author-only HTML comments, validates `STAGE.json` SHA-256 hardware/environment/git-base receipts, enforces shell parity (`SHELL-ps51.md`, `SHELL-cmd.md`, `SHELL-gitbash.md`), and prepends the identical static rules digest at **byte 0** across every worker so parallel turns share warm LLM KV caches.
- **Independent Semantic Gate (`briefs/check-brief-semantic.ps1` + `briefs/semantic-review/`):** `0`-token structural/vagueness preflight across all brief kinds + SHA-256-bound `SEMANTIC.json` receipt gate on `DEPLOY`, `DESIGN`, and high-risk `FIX` lanes.
- **Pre-Flight Anti-Ambush Linter (`scripts/check-test-ambush.ps1`):** Scans read-only existing tests before dispatch to catch hidden traps before a worker hits a surprise failure mid-turn:
  - `AMB01`: hard-coded file/item counts in legacy assertions
  - `AMB02`: flipped feature flags vs new spec
  - `AMB03`: narrow enum/category allowlists
  - `AMB04`: empty/zero-SKU assumptions

---

## 2. TurboKit (Rules J1–J8) & Zero-Dep Codemap

Speeds up both **reading** and **testing** without relaxing a single assertion:

### Zero-Dep Universal Codemap (`scripts/gen-codemap.mjs`)
- Scans JavaScript, TypeScript, Python, and PowerShell repositories in **~20–150 ms** with zero external dependencies and zero LLM tokens.
- Emits `CODEMAP.md` containing exact `@line` locators for classes, functions, HTTP endpoints, and SQL tables so workers jump directly to `StartLine..EndLine` slices instead of reading whole files.

### 3-Tier Test Funnel & Warm Memoization (`skills/fast-tests/`, `scripts/install-warm-turbo.ps1`)
| Rule | Mechanism | Effect |
|---|---|---|
| **J1–J2** | Ephemeral port `0` (`127.0.0.1:0`), isolated `TEMP`/`HOME`, zero fixed `sleep >= 1s` | Eliminates port collisions and artificial test waits |
| **J3–J5** | Parallel test workers (`PRIORITY_BELOW_NORMAL`), heavy/e2e `@load-sensitive` tests isolated in wave 2 | Saturates CPU cleanly without starving interactive harnesses |
| **J6** | `scripts/check-fast-tests.ps1` static AST/regex linter | Blocks slow `sleep()` calls and fixed-port regressions at closeout |
| **J7** | `run-turbo-warm.mjs` (Node) & `run-pytest-warm.py` (Python) SHA-256 transitive closure cache + `tsc --incremental` | Re-runs only suites whose inputs/imports actually changed (`<1s` warm hit) |
| **J8** | **3-Tier Funnel:** **Tier 0** single file (`<1s` while coding) -> **Tier 1** `--impacted` (`1–5s` per item checkpoint) -> **Tier 2** `TURBO_NO_CACHE=1 --full` (**once** at Closing via `lane-verify.ps1`) | Prevents `1,000`-test full-suite runs on every 2-line edit |

---

## 3. Turn-Per-Item Orchestration & Auto-Reprompt (`Opera Conductor`)

Located in `scripts/orch-tick.ps1`, `orchestrator/sidecar.json`, `orchestrator/goals/SCHEMA.md`, and the native **Claude Code Mirror** (`scripts/claude-orch-*.ps1`, `scripts/_claude-transport.ps1`):

- **3-Minute Heartbeat Inside the 5-Min KV-Cache TTL:** Cron ticks every `3` minutes on lean medium-tier models, keeping provider KV caches warm across evaluations.
- **Turn-Per-Item Verification (`GOAL.json` Libretto):** Before advancing `tN -> tN+1`, the Conductor checks every `REQ-XX` assigned to `tN` against its concrete `acceptance_check` (commit SHA, test count, HTTP `200`, Playwright smoke output) and stamps `VERIFIED` or `FAILED_VERIFY` (blocking progression until fixed).
- **Mechanical `SHIP_LOCK`:** `orch-tick.ps1` computes `REQS: <verified>/<total> VERIFIED | SHIP_LOCKED` (or `GOAL_MET`). While `SHIP_LOCKED`, the Conductor refuses `READY TO SHIP` and dispatches the next turn for unverified items unless explicitly waived by the operator.
- **Dead-Musician Stall Watchdog (`-StallMinutes 10`):** Any idle worker missing `HANDOFF.md` for `>= 10` minutes is flagged `[STALLED <N>m]` (`stalled_dead=1`); the Conductor inspects `PROGRESS.log` + worktree artifacts and launches a continuation recovery turn (`tNb`) rather than letting a slice rot silently.
- **Self-Rotation Guard (`-AutoRotateSelf`, `-RotateIfHot`):** Automatically snapshots state and rotates the coordinator conversation at `>= 160K` tokens or `>= 20` tool turns to prevent coordinator context bloat.
- **Atomic Concurrency Lock & Mission Control Board:** Uses `state.lock`, FIFO evaluation throttling (`-MaxEvalsPerTick 2`), standing `ANSWERS.md`, and outputs a 3-block live scoreboard (`ACTION NEEDED FROM OPERATOR`, `PIPELINE PROGRESS`, `LIVE WORKERS`) into `status.md`.
- **Safe Ship Gate (`skills/ship-and-verify/SKILL.md`):** Never merges, pushes, or deploys without explicit operator authorization on a named commit SHA.

---

## 4. Context Mode & Local Memory Layer (`3-Layer Stack`)

EffTurboCache pairs naturally with [`mksglu/context-mode`](https://github.com/mksglu/context-mode) (zero overlap — each solves a different layer of context waste):

```text
+-----------------------------------------------------------------------------+
| LAYER 1: CONTROL PLANE — EffTurboCache (this repository)                    |
|  • Byte-0 warm prefix briefs (v5.1), CODEMAP @line targeting, AMBUSH gates  |
|  • 3-tier test funnel (Tier 0 -> Tier 1 -> Tier 2 once), Opera GOAL.json    |
+-----------------------------------------------------------------------------+
| LAYER 2: IN-SESSION TOOL COMPRESSION — mksglu/context-mode (optional)       |
|  • Hooks (Claude Code / Codex / Gemini CLI) + stdio MCP (`ctx_execute`,     |
|    `ctx_batch`, `ctx_search`, `ctx_resume`) keep >4 KB outputs out of chat  |
|  • Compresses noisy builds/logs/curl/files by ~95–99% inside a session     |
+-----------------------------------------------------------------------------+
| LAYER 3: CROSS-SESSION MEMORY — Local SQLite FTS5 (`rig-mem`)               |
|  • Sub-2 ms (`~1.15 ms`) FTS5 recall of ship SHAs, architecture decisions,   |
|    and gotchas across orchestrator rotations and fresh worker conversations |
+-----------------------------------------------------------------------------+
```

- **When to pair with `context-mode`:** Require Node `>= 24.15.0` (built-in `node:sqlite`), install in Claude Code (`claude plugin marketplace add mksglu/context-mode && claude plugin install context-mode@context-mode`), or add `"command": "node", "args": [".../cli.mjs", "server"]` as an MCP tool server in other agents.

---

## 5. Zero-Orphan Process Hygiene Policy (`Rule K`)

Defined canonically in [`rules/process-hygiene.md`](rules/process-hygiene.md) and enforced mechanically by [`scripts/lane-procs.ps1`](scripts/lane-procs.ps1) and [`scripts/rule-copies-check.ps1`](scripts/rule-copies-check.ps1):

1. **K1 — Shutdown every delivery process (Local + Remote VM / SSH):** Every shell (`powershell`, `pwsh`, `cmd`, `bash`), runtime (`node`, `python`, `cargo`, `java`), test runner, watcher, dev/preview server, browser instance, SSH tunnel, or helper spawned during work MUST be terminated before reporting `DONE`, `PARTIAL`, or `BLOCKED` — on both **local hosts** and **remote VMs**.
2. **K2 — Sole automatic exception:** Only a final delivered `.exe` or sanctioned target service explicitly started/restarted by an operator-ordered deploy script (`deploy.ps1`, `app.service`) may stay running unattended.
3. **K3 — Explicit permission for anything else:** Keeping any dev server, tunnel, watcher, or probe alive requires explicit current-turn operator approval stating **host, process name, PID, command/port, reason, and stop command**.
4. **K4 — Measured verification & mandatory footer:** Workers run `lane-procs.ps1 -Mode Snapshot` at Item 0 and `-Mode Audit` at Closing, reporting exact live counts in `HANDOFF.md` and every reply:
   ```text
   PROCESSES: <n> stopped (<names/PIDs or none>) | <m> left running (<sanctioned/approved PIDs, else 0>)
   ```
5. **No Drift (`scripts/rule-copies-check.ps1`):** Verifies mirrored copies of Rule K across agent global configs match byte-for-byte.

---

## 6. Sanitized Example Brief & Goal Libretto

All local paths, credentials, IPs, and proprietary project names are completely scrubbed from the examples included in this repository:

- Full sanitized Delegation Brief v5.1: [`examples/example-brief-v5.md`](examples/example-brief-v5.md)
- Matching `agentops-goal/1` Libretto (`SHIP_LOCK` tracking): [`examples/example-goal.json`](examples/example-goal.json)
- Libretto schema spec: [`orchestrator/goals/SCHEMA.md`](orchestrator/goals/SCHEMA.md)
- Canonical Zero-Orphan Hygiene Policy: [`rules/process-hygiene.md`](rules/process-hygiene.md)

<details>
<summary><b>Preview: How Brief v5.1 + GOAL.json + TurboKit lock together in one turn</b></summary>

```markdown
# BRIEF v5 | acme-billing-t2-worker | turn 2 | FIX
> Issued: 2026-12-14 00:00 UTC (CANON OK)
...
## 1. Objective
- **Goal:** Deliver Slice 2 (`P2-CSV-Export`) on `<WORK>` with UTF-8 BOM streaming, `Decimal` totals, and `=,+,-,@` formula escaping.
- **Target REQs:** `REQ-02`, `REQ-03` (from `<OPS>/orchestrator/goals/acme-billing.json`)
| AC  | Claim | Command | Expected |
| AC1 | Formula-safe streaming exporter | `python -m unittest tests.unit.test_exporter -v` | Exit 0 |
| AC2 | HTTP CSV endpoint + validation | `python -m unittest tests.integration.test_export_api -v` | Exit 0 |
| AC3 | Full verify (`TURBO_NO_CACHE=1`) + Rule K | `lane-verify.ps1 ...` + `lane-procs.ps1 -Mode Audit` | Exit 0 (`0 left running`) |
```

</details>

---

## 7. Measured Production Telemetry (Before & After per Tool)

All figures below come directly from measured local runs (`scripts/rig-scorecard.ps1` across a 12-hour multi-pipeline production window covering **31 worker sessions** and **8 auto-rotated orchestrator cycles**, plus live tool timings — not estimates):

### A. Worker Turns — Early Feature Turns (`t1–t2`) vs Full Brief v5.1 + Codemap + 3-Tier Funnel (`t4–t6`)
*(Scoped across equal ~20-edit feature implementation turns from `rig-scorecard.ps1`: early baseline `n=4` avg `20.2` edits/turn vs full-stack mature turns `n=7` avg `19.9` edits/turn)*

| Metric (per Worker Turn) | Before (`t1–t2`, `n=4`) | After (`t4–t6`, `n=7`) | Measured Delta | Primary Driver |
|---|---:|---:|---:|---|
| **Peak Context Tokens** | `377,061` | `178,986` | **`-52.5%`** | `CODEMAP.md` + targeted reads |
| **Uncached Input Tokens** | `494,243` | `211,455` | **`-57.2%`** | `WORKER-PREFIX-v5` + trimmed test logs |
| **File Reads per Turn** | `69.0` | `30.1` | **`-56.4%`** | `@line` symbol/route index |
| **Shell Commands per Turn** | `32.2` | `20.1` | **`-37.6%`** | 3-tier funnel + ambush pre-check |
| **Model Tool Calls per Turn** | `57.5` | `40.4` | **`-29.7%`** | Bundled parallel execution |
| **Prompt Cache Hit Rate** | `96.0%` | `95.7%` | **Sustained ~96%** (`93.4%` across all `31` workers) | Immutable byte-0 prefix |

### B. Session Orchestrator — Long Unrotated Session vs Auto-Rotating 3-Min Opera Conductor

| Metric | Unrotated Orchestrator (`n=1`) | Auto-Rotating (`-AutoRotateSelf`, `n=8`) | Measured Delta |
|---|---:|---:|---:|
| **Peak Context Size** | `494,343` tokens | `98,501` tokens | **`-80.1%`** |
| **Uncached Input Tokens** | `1,488,130` tokens | `183,072` tokens | **`-87.7%`** |
| **Tool Calls / Cycle** | `204` | `27.6` | **`-86.5%`** |
| **File Reads / Cycle** | `83.0` | `14.5` | **`-82.5%`** |

### C. Per-Tool Benchmarks & Gate Timings

| Component | Measured Result | Token Cost | Notes |
|---|---|---:|---|
| **`TurboKit` (`run-pytest-warm.py`)** | **`35 min` -> `125s` (`16.8x` faster)** | `0` | Observed on a `1,000`-test Python regression battery via parallel isolation + Tier 0/1 funnel |
| **`gen-codemap.mjs`** | **`20.1 ms`** (`35` prod + `23` test files -> `6,855 B`) | `0` | Instant symbol/route/table index replacing blind repo scanning |
| **`check-brief-v5.ps1`** | Emits `~4.6–5.1 KB` byte-0 prefix, strips `~3.7–4.1 KB` author noise | `0` | `22/22` cases passing in `verify/briefs-v5-selftest` |
| **`claude-orch` Suite** | `32/32` passing assertions | `0` | Verified in `verify/claude-orch-selftest` |
| **`rig-mem` (SQLite FTS5)** | **`1.15 ms`** recall latency | Minimal | Sub-2 ms cross-session recall on local WAL SQLite |
| **`lane-procs.ps1` (Rule K)** | `0` unintended processes left across audited closeouts | `0` | Catches dev servers, headless Chromium, child shells locally & over SSH |
| **`context-mode` (companion)** | Up to **`95–99%`** bulky output byte reduction (`ctx_*`) | `~400–800 B` reply | Upstream benchmark; live-verified `9` MCP tools on Node `24.24.0` |

---

## 8. Honest Engineering Assessment

No hype — here is an objective engineering scorecard of what shines and what still needs work:

### Where It Excels (`9/10` Architecture)
- **Prevents long-session collapse:** Most agent harnesses optimize a single prompt; very few keep `31+` multi-turn sessions coherent, cached (`93.4%` avg hit), bounded (`<180K` peak context), and honest to a `GOAL.json` ship-lock.
- **Zero-trust verification:** Separating **worker execution** from **conductor verification**, locking write paths (`STAGE.json`), and quarantining flaky assertions keeps quality high even on cheaper/faster worker models.
- **Process hygiene actually saves machines:** Killing child `node`/`python`/headless Chromium trees before closing turns eliminates RAM creep and ghost ports (`EADDRINUSE`) across back-to-back runs.

### Real Limitations Today (`6/10` Portability Out-of-the-Box)
- **Windows / PowerShell 5.1 Coupled:** Most control scripts (`orch-tick.ps1`, `lane-*.ps1`, `check-brief-*.ps1`) are written in PowerShell `5.1` (`SHELL-ps51.md`). Mac/Linux users cannot run the orchestrator scripts natively without `pwsh` or a thin Node/Python port.
- **Overkill for trivial 2-minute tasks:** Staging `STAGE.json`, running 3 brief gates, and creating a worktree adds `~30–60s` of ceremony — great for multi-slice features (`>= 10` min), unnecessary for fixing a 1-line CSS typo.
- **Requires coordinator discipline:** If you forget to update `CODEMAP.md` or leave `GOAL.json` vague, workers fall back to manual searching.
- **`context-mode` prerequisites:** Pairing `mksglu/context-mode` requires Node `>= 24.15.0` and native `PreToolUse`/`PostToolUse` host hooks for automatic interception (in hosts without hook plumbing, it works as manual `ctx_*` MCP tools).

---

## 9. Multi-Agent Skill Pack & Cross-Platform CLI (Built-In)

This repository is now **directly installable** across **Claude Code**, **Vercel `skills.sh`**, **Cursor**, **Codex**, **Gemini CLI**, **Antigravity**, and **Agensi.io** via standard `skills/*/SKILL.md` modules, `.claude-plugin/` manifests, a zero-dependency Node CLI (`bin/effturbocache.mjs`), and a portable SQLite FTS5 memory MCP (`mcp/rig-mem/server.py`, storing state in `${EFFTURBO_HOME:-~/.effturbocache}/rig.sqlite3`).

### Included Skills (`6` Standard `SKILL.md` Modules)
| Skill | Scope |
|---|---|
| `skills/brief-v5/SKILL.md` | Warm-cache Delegation Briefs v5.1, `STAGE.json`, Rule 0 distillation, anti-ambush gate |
| `skills/fast-tests/SKILL.md` | TurboKit `J1–J8`, 3-tier test funnel (`run-turbo-warm.mjs`, `run-pytest-warm.py`) |
| `skills/codemap/SKILL.md` | Zero-dep `@line` symbol/route/table indexer (`gen-codemap.mjs`, ~20 ms, `0` tokens) |
| `skills/opera-conductor/SKILL.md` | `GOAL.json` Libretto, per-REQ gate, mechanical `SHIP_LOCK`, stall recovery & rotation |
| `skills/process-hygiene/SKILL.md` | Canonical Rule K (`K1–K4`) zero-orphan shutdown (local + remote SSH/VM) |
| `skills/ship-and-verify/SKILL.md` | 6-step Ship Gate, merge/push, parity verification & clean worktree removal |

---

## 10. Install, Directory Layout & Quick Start

### 1-Command Install

**Claude Code (Plugin + 6 Skills + `effturbocache-mem` FTS5 MCP):**
```bash
claude plugin marketplace add xellunexx/effturbocache
claude plugin install effturbocache@effturbocache
```

**Vercel `skills.sh` (Claude Code / Cursor / Codex / Antigravity / 20+ agents):**
```bash
npx skills add xellunexx/effturbocache
```

**Portable CLI & MCP Smoke Check (Windows / macOS / Linux, Node >= 18):**
```bash
git clone https://github.com/xellunexx/effturbocache.git
cd effturbocache
node bin/effturbocache.mjs doctor
node bin/effturbocache.mjs codemap --root . --out ./CODEMAP.md
node bin/effturbocache.mjs check-goal examples/example-goal.json
node bin/effturbocache.mjs proc-audit
```

**Manual MCP Registration (Cursor / Gemini CLI / Antigravity `mcp_config.json`):**
```json
{
  "mcpServers": {
    "effturbocache-mem": {
      "command": "node",
      "args": ["/absolute/path/to/effturbocache/bin/effturbocache.mjs", "mcp-mem"]
    }
  }
}
```

### Directory Layout

| Folder | Contents |
|---|---|
| `.claude-plugin/` & `.mcp.json` | Native plugin & MCP manifests (`marketplace.json`, `plugin.json`) |
| `bin/effturbocache.mjs` | Zero-dep cross-platform CLI (`doctor`, `codemap`, `init-goal`, `check-goal`, `proc-audit`, `mcp-mem`) |
| `skills/` | 6 modular `SKILL.md` packs (`brief-v5`, `codemap`, `fast-tests`, `opera-conductor`, `process-hygiene`, `ship-and-verify`) |
| `mcp/rig-mem/` | Portable pure-stdlib Python SQLite FTS5 memory MCP (`server.py`, `config.json`) |
| `briefs/` | `DELEGATION-BRIEF-v5.template.md`, `LANE-RULES-v2.md`, `WORKER-PREFIX-v5.md`, `SHELL-*.md`, `check-brief-v5.ps1`, `check-brief-semantic.ps1`, `semantic-review/` |
| `scripts/` | `orch-tick.ps1`, `lane-*.ps1`, `check-fast-tests.ps1`, `check-test-ambush.ps1`, `gen-codemap.mjs`, `ui-smoke.mjs`, `rig-scorecard.ps1`, `install-warm-turbo.ps1`, `rule-copies-check.ps1`, `claude-orch-*.ps1` |
| `orchestrator/` | `sidecar.json`, `goals/SCHEMA.md`, `CLAUDE-MIRROR.md`, `claude-orch-prompt.md`, `claude-mirror.json` |
| `rules/` | Canonical `process-hygiene.md` (Rule K — Local + Remote VM / SSH) |
| `examples/` | Fully scrubbed [`example-brief-v5.md`](examples/example-brief-v5.md) & [`example-goal.json`](examples/example-goal.json) |
| `verify/` | `briefs-v5-selftest/` (`22/22` cases) and `claude-orch-selftest/` (`32/32` cases) |

### Full Windows PowerShell 5.1 Rig Quick Start

```powershell
# 1. Generate a zero-dep codemap (~20-150ms)
node .\scripts\gen-codemap.mjs --root "C:\path\to\repo" --out ".\CODEMAP.md"

# 2. Gate a v5 brief (emits v5.1 warm-prefix .worker.md) + Semantic & Anti-Ambush checks
powershell -NoProfile -ExecutionPolicy Bypass -File .\briefs\check-brief-v5.ps1 .\my-brief.md
powershell -NoProfile -ExecutionPolicy Bypass -File .\briefs\check-brief-semantic.ps1 .\my-brief.worker.md -PreflightOnly
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check-test-ambush.ps1 -Work "C:\path\to\repo" -Brief .\my-brief.worker.md

# 3. Install 3-tier warm-cache test runner into a Node or Python project
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\install-warm-turbo.ps1 -Repo "C:\path\to\repo" -Project "myapp" -Kind node

# 4. Run full selftests (22/22 brief compiler + 32/32 Claude Code mirror)
powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\verify\briefs-v5-selftest\run-selftest.ps1
powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\verify\claude-orch-selftest\run-selftest.ps1
```
