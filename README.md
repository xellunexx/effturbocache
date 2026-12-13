# EffTurboCache — AgentOps Brief v5.1, TurboKit, Session Orchestrator & Cache Stack

> Deterministic control-plane harness for AI coding agents (Antigravity / Gemini, Claude Code, Codex, Devin): cuts worker context by **~55–60%**, blind reads by **~70%**, test suites from **25–35 min to seconds**, orchestrator idle overhead by **~90%**, and enforces zero-orphan process hygiene locally and on remote VMs.

---

## Architecture Pillars

1. **Brief Policy v5.1 + Static Warm Prefix (`briefs/`)**
   - `DELEGATION-BRIEF-v5.template.md` + `check-brief-v5.ps1`: deterministic CANON compiler validating stage receipts (`STAGE.json`), SHA-256 baseline/env binding, write-ownership sets, shell parity (`SHELL-ps51.md`, `SHELL-cmd.md`, `SHELL-gitbash.md`), and explicit `DEPLOY` authorization.
   - `WORKER-PREFIX-v5.md`: byte-identical 3.9 KB static rules + discipline digest prepended at **byte 0** of emitted `.worker.md` briefs for cross-worker LLM prefix cache sharing.
   - `check-brief-semantic.ps1` + `semantic-review/`: independent 0-token semantic preflight + SHA-256-bound `SEMANTIC.json` receipt gate.

2. **TurboKit — Rules J1–J8 & 3-Tier Test Funnel (`skills/fast-tests/`, `scripts/check-fast-tests.ps1`, `scripts/install-warm-turbo.ps1`)**
   - **Rule J1–J6:** Ephemeral port `0`, zero raw sleeps `>= 1s`, isolated temp dirs, parallel workers at `PRIORITY_BELOW_NORMAL`, `@load-sensitive` wave-2 tail isolation, and static AST/regex linter `check-fast-tests.ps1`.
   - **Rule J7 (Warm Cache):** SHA-256 transitive closure memoization + `tsc --incremental` (`<1s` warm no-op runs).
   - **Rule J8 (3-Tier Funnel):**
     - **Tier 0** while editing: single touched file/case only (`<1s`)
     - **Tier 1** at item checkpoints: `run-turbo-warm.mjs --impacted` (Node) / `run-pytest-warm.py --impacted` (Python) (`1–5s`)
     - **Tier 2** at Closing: `lane-verify.ps1` forces `TURBO_NO_CACHE=1` once (`--full`)

3. **Zero-Dep Universal Codemap (`scripts/gen-codemap.mjs`) & Pre-Flight Anti-Ambush Linter (`scripts/check-test-ambush.ps1`)**
   - `gen-codemap.mjs`: scans JS/TS/Python/PowerShell repos in `~50–150ms` into compact `CODEMAP.md` with `@line` symbol, HTTP route, and SQL table locators so workers read targeted slices instead of scanning 40–80 files.
   - `check-test-ambush.ps1`: 0-token pre-flight scanner catching hardcoded counts (`AMB01`), flipped feature-flags (`AMB02`), category allowlists (`AMB03`), and 0-SKU assertions (`AMB04`) in read-only test files before a worker hits Rule I3.

4. **Auto-Rotating 3-Minute Session Orchestrator + Mission Control Board (`scripts/orch-tick.ps1`, `orchestrator/`)**
   - Runs every **3 minutes** (inside the 5-minute LLM KV-cache TTL) on lean workers, auto-rotates at `160k` tokens / `20` turns (`-AutoRotateSelf`), never stalls on background tasks, enforces standing `ANSWERS.md`, and emits a live 3-block **Mission Control Board** (`ACTION NEEDED FROM XEL`, `PIPELINE PROGRESS`, `LIVE WORKERS`) in `status.md`.
   - Includes full **Claude Code Mirror Orchestrator** (`scripts/claude-orch-*.ps1`, `_claude-transport.ps1`, `orchestrator/CLAUDE-MIRROR.md`).

5. **Playwright Visual Smoke Gate (`scripts/ui-smoke.mjs`), Rig Scorecard (`scripts/rig-scorecard.ps1`), Ship Pipeline (`skills/ship-and-verify/SKILL.md`), & Rule K Hygiene (`rules/process-hygiene.md`, `scripts/lane-procs.ps1`, `scripts/rule-copies-check.ps1`)**
   - Headless Desktop + Mobile Playwright visual/console/overflow gate, 1-second telemetry scorecard across transcripts, 6-step `ship-and-verify` live deploy + parity pipeline, and unbreakable **Rule K** zero-orphan process shutdown across both **local hosts** and **remote VMs / SSH targets**.

---

## Directory Layout

| Folder | Contents |
|---|---|
| `briefs/` | `DELEGATION-BRIEF-v5.template.md`, `LANE-RULES-v2.md`, `WORKER-PREFIX-v5.md`, `SHELL-*.md`, `check-brief-v5.ps1`, `check-brief-semantic.ps1`, `semantic-review/` |
| `scripts/` | `orch-tick.ps1`, `lane-*.ps1`, `check-fast-tests.ps1`, `check-test-ambush.ps1`, `gen-codemap.mjs`, `ui-smoke.mjs`, `rig-scorecard.ps1`, `install-warm-turbo.ps1`, `rule-copies-check.ps1`, `claude-orch-*.ps1` |
| `orchestrator/` | `sidecar.json`, `CLAUDE-MIRROR.md`, `claude-orch-prompt.md`, `claude-mirror.json`, `UPGRADE-FOR-CLAUDE-v2.2.md` |
| `skills/` | `fast-tests/` (`SKILL.md`, `run-turbo-warm.mjs`, `run-pytest-warm.py`), `ship-and-verify/SKILL.md` |
| `rules/` | Canonical `process-hygiene.md` (Rule K — Local + Remote VM) |
| `verify/` | `briefs-v5-selftest/` (`22/22` cases) and `claude-orch-selftest/` (`32/32` cases) |

---

## Quick Start

```powershell
# 1. Generate a zero-dep codemap (~80ms)
node .\scripts\gen-codemap.mjs --root "C:\path\to\repo" --out ".\CODEMAP.md"

# 2. Gate a v5 brief (emits v5.1 warm-prefix .worker.md) + Semantic & Anti-Ambush checks
powershell -NoProfile -ExecutionPolicy Bypass -File .\briefs\check-brief-v5.ps1 .\my-brief.md
powershell -NoProfile -ExecutionPolicy Bypass -File .\briefs\check-brief-semantic.ps1 .\my-brief.worker.md -PreflightOnly
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check-test-ambush.ps1 -Work "C:\path\to\repo" -Brief .\my-brief.worker.md

# 3. Install 3-tier warm-cache test runner into a Node or Python project
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\install-warm-turbo.ps1 -Repo "C:\path\to\repo" -Project "myapp" -Kind node

# 4. Run full v5 brief compiler selftest (22/22)
powershell -NoProfile -ExecutionPolicy Bypass -File .\verify\briefs-v5-selftest\run-selftest.ps1
```
