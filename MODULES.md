# EffTurboCache — Module Boundaries & Versioned Contracts

EffTurboCache is separated into **two independent modules** with distinct platform requirements, installation scopes, owner test suites, and compatibility guarantees.

---

## Module Matrix

| Module | Package / Install Scope | Supported Platforms & Runtime | Owner Test Suite(s) | Version & Contract |
|---|---|---|---|---|
| **`portable-core`** | Included in `npm pack`, `npx skills add xellunexx/effturbocache`, and `claude plugin install` | Windows / macOS / Linux (`Node >= 18`, `Python 3.10+` stdlib) | `npm run test:portable`, `npm run test:mem`, `npm run test:pack`, `npm run bench:multi` | `1.1.0` (`effturbocache.mjs`, `agentops-goal/1`, `effturbocache-mem-export/1`, `effturbocache-mode/1`, `effturbocache-proc-baseline/2`) |
| **`win-orchestrator`** *(optional)* | Full `git clone` only (excluded from npm tarball) | Windows PowerShell 5.1+ (`WMI` / Win32 Job Objects, `NTFS` junctions) | `verify/briefs-v5-selftest/run-selftest.ps1`, `briefs/semantic-review/tests/run-semantic-tests.ps1`, `verify/claude-orch-selftest/run-selftest.ps1` | `1.1.0` (`WORKER-PREFIX-v5`, `STAGE.json`, `SEMANTIC.json`, `orch-tick`, `claude-orch-*`) |

---

## What Each Component Actually Does (No Overclaims)

| Category | Tools / Files | Exact Mechanism | Explicit Boundary |
|---|---|---|---|
| **Reduces Repeated Work** | `skills/fast-tests/templates/run-turbo-warm.mjs`, `skills/fast-tests/templates/run-pytest-warm.py`, `bench-multi.mjs` | Runs only impacted tests (local import closure / Python AST graph) during coding, caches passing transitive closure SHA-256s across unchanged suites, then runs full uncached Tier 2 at closeout | Saves test-file executions and repo discovery reads. Does **not** measure or guarantee provider KV prompt-cache hit rates unless measured separately via `bench-ab-live.mjs` |
| **Enforces Workflow & Verification Rules** | `bin/effturbocache.mjs` (`check-goal`, `seal-goal`, `waive`, `proc-audit`, `toggle`), `rules/process-hygiene.md`, *(Windows rig: `briefs/check-brief*.ps1`, `claude-worker-host.ps1`)* | Deterministic `GOAL.json` gates, SHA-256 sealed manifests, HMAC-signed out-of-repo operator waivers, `shell:false` command verification, fail-closed Job Objects (`win-orchestrator`), and `pid:start` baseline/diff hygiene checks | `proc-audit` is a snapshot audit sweep of runtime names, **not** kernel process containment (`KILL_ON_JOB_CLOSE` in `win-orchestrator` provides OS containment on Windows) |
| **Navigation & Local Memory Only** | `scripts/gen-codemap.mjs`, `mcp/rig-mem/server.py`, `skills/*/SKILL.md` | Regex symbol/route scanner emitting `@line` `CODEMAP.md` hints (with explicit `TRUNCATED` banners when capped); local SQLite WAL + FTS5 BM25 memory MCP with explicit collision modes and backup/export/restore | `codemap` is Tier 0 regex navigation, **not** a full semantic AST compiler; `rig-mem` is strictly local-only unless `allow_external_llm=true` or `EFFTURBO_ALLOW_EXTERNAL_LLM=1` is set |

---

## Versioned Compatibility Notes (`1.1.0`)

- **Stable CLI exit codes (`bin/effturbocache.mjs`):**
  - `check-goal`: `0` (`GOAL_MET`), `2` (`SHIP_LOCKED` / invalid schema / untrusted waiver or CWD), `3` (`SHIP_LOCK_BYPASSED` when toggled off without `--allow-bypass`).
  - `proc-audit`: `0` (`CLEAN`), `1` (`UNSAFE` newly leaked runtime PIDs).
- **Stable schemas:**
  - `agentops-goal/1` (`orchestrator/goals/SCHEMA.md`)
  - `effturbocache-mem-export/1` (`rig_export` / `rig_restore`)
  - `effturbocache-mode/1` (`toggle on|off|status`)
  - `effturbocache-proc-baseline/2` (`proc-audit --baseline|--diff`)
- **Minimal Portable Uninstall / Reset:** remove `.mcp.json` entry / `npm uninstall -g effturbocache` and optionally delete `${EFFTURBO_HOME:-~/.effturbocache}` (`mode.json`, `waivers/`, `seals/`, `rig.sqlite3`).
