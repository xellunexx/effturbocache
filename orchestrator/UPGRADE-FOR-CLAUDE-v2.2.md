# AgentOps Rig Upgrade Delta for Claude Code Mirror (`8678eb6` -> `f57f1cf`, v2.2 / Brief v5.1)

> **Date:** 2026-12-13 18:00 Europe/Sofia  
> **Repo:** `C:\Users\ochak\agentops` (`origin/main` at `f57f1cf` — all shared scripts are ALREADY on disk and tested!)  
> **Goal:** Bring the Claude Code mirror orchestrator (`scripts/claude-orch-*.ps1`, `scripts/_claude-transport.ps1`, `orchestrator/claude-orch-prompt.md`, `orchestrator/claude-mirror.json`) up to full parity with Antigravity Rig v2.2 / Brief v5.1.

---

## 1. What Already Shipped in Shared `agentops` (Zero Re-Implementation Needed)
All of these files are already live in `C:\Users\ochak\agentops` (`8350e2e`, `802b6e5`, `6fd3863`, `f57f1cf`):

1. **`briefs/WORKER-PREFIX-v5.md` + `briefs/check-brief-v5.ps1` (Brief v5.1 Static Warm Prefix):**
   - `check-brief-v5.ps1` prepends the byte-identical pure-ASCII `WORKER-PREFIX-v5.md` (`3.9 KB`, Rules A–K + PS 5.1 shell cheat-sheet + TDD/Debug/Verify digest + Rule H10 batching + Rules J7/J8) at **byte 0** of every emitted `.worker.md`.
   - **Measured live proof (`d7f85d80`):** `read_file` dropped from `30–80` -> **`12`** (-65%), peak context dropped from `220k–429k` -> **`117k`** (~50%); `22/22` `briefs-v5-selftest` PASS.
2. **`scripts/gen-codemap.mjs` (Universal Zero-Dep Codemap Generator — `54ms–154ms`):**
   - Scans JS/TS/JSX/TSX/Python/PS1 and emits compact `maps/<project>/CODEMAP.md` (every file, exports/functions/classes, HTTP routes, SQL tables, `@line` locators, internal deps).
   - Already generated for `infraerp` (`53.9ms`, 203 routes, 77 tables), `isport` (`154.1ms`, 122 files), and `docautomate` (`82.6ms`, 226 routes, 34 tables).
3. **`scripts/check-test-ambush.ps1` (Deterministic 0-Token Pre-Flight Anti-Ambush Linter):**
   - Scans all **read-only** test files in `<WORK>` for hardcoded exact counts (`AMB01`), `enabled===false` feature flags (`AMB02`), category allowlists (`AMB03`), and 0-SKU assertions (`AMB04`) colliding with the upcoming brief BEFORE launch.
4. **`skills/fast-tests/templates/run-turbo-warm.mjs` & `run-pytest-warm.py` (Rules J7 & J8 — 3-Tier Test Funnel):**
   - **Tier 0 (while editing, `<1s`):** 1 test file / single test case only; NEVER run full suite mid-edit.
   - **Tier 1 (item snapshots, `1–5s`):** `--impacted` (deterministic git-diff reverse import/AST closure) or default warm cache (SHA-256 closure in `%TEMP%`).
   - **Tier 2 (Closing `lane-verify.ps1`, ONCE):** `lane-verify.ps1` now forces `TURBO_NO_CACHE=1` during `-FullTestCmd` and supports `-SkipFocusedWhenFull` to avoid running focused tests twice.
5. **`scripts/ui-smoke.mjs` (Headless Playwright Visual & Runtime Smoke Gate):**
   - Ephemeral `127.0.0.1:0` server, Desktop `1440x900` + Mobile `390x844` screenshots, asserts HTTP 200, 0 page/console errors, 0 broken images/external hotlinks, 0 horizontal overflow.
6. **`scripts/rig-scorecard.ps1` & `scripts/install-warm-turbo.ps1`:**
   - 1-second telemetry KPI scorecard + 1-command repo warm-turbo/codemap installer.

---

## 2. Exact 5 Upgrades to Apply to the Claude Code Mirror (`claude-orch-*`)

| # | Target File(s) | Exact Change Required | Why (Measured Today) |
|---|---|---|---|
| **1** | `scripts/_claude-transport.ps1`, `scripts/claude-orch-tick.ps1` | Update any `# BRIEF v5 \|` header regex to multiline `(?m)^# BRIEF v[45] \|` (and recognize `^# AGENTOPS WORKER v5\.1`) so v5.1 warm-prefix `.worker.md` files parse cleanly. | `.worker.md` now starts at byte 0 with `# AGENTOPS WORKER v5.1 -- STATIC WARM PREFIX`. |
| **2** | `scripts/claude-orch-evalcmd.ps1`, `orchestrator/claude-orch-prompt.md` | Allow `gen-codemap.mjs` + `check-test-ambush.ps1` in the fixed-surface `dontAsk` evaluator wrapper (`claude-orch-evalcmd.ps1`), and require the evaluator to: (a) refresh `maps\<project>\CODEMAP.md` before staging, (b) run `check-test-ambush.ps1 -Work "<WORK>" -Brief "<worker.md>"` before launch and pre-authorize any intentional Rule I2 `OBSOLETE` lines in `Owned`, (c) always read `<T1>\ANSWERS.md` for standing operator rulings, (d) bundle adjacent small slices into cohesive 10–20m turns, (e) never pause a worker waiting on a background task while `HANDOFF.md` is missing. | Eliminates 1-minute 0-edit ambush pauses and cuts worker `read_file` calls by ~65%. |
| **3** | `scripts/claude-orch-schedule.ps1`, `scripts/claude-orch-tick.ps1`, `orchestrator/claude-mirror.json` | Set poll cadence to **3 minutes** (inside the 5m KV cache TTL so warm cache stays hot!). Run routine evaluator ticks on **Sonnet** (not Opus), and cap/auto-rotate any reused evaluator session at **`160k` cached tokens / `20` turns** (opt-in flag only, never archive manual callers). | Stopped a `59.5M`-token / `494k`-peak orchestrator snowball (~85–90% orchestrator cost reduction). |
| **4** | `orchestrator/claude-orch-prompt.md` | Reference `maps\<project>\CODEMAP.md` in Brief §0, enforce **Rule J7/J8 (3-Tier Test Funnel: Tier 0 `<1s` -> Tier 1 `--impacted` `1–5s` via `run-pytest-warm.py` / `run-turbo-warm.mjs` -> Tier 2 `--full` ONCE at Closing with `lane-verify.ps1 -SkipFocusedWhenFull`)**, and enforce **Rule H10** (batch reads & multi-edits). | Cuts inner-loop test wait from minutes to `<1–5s` and cuts tool roundtrips in half. |
| **5** | `verify/claude-orch-selftest/run-selftest.ps1` | Add regression tests for: (a) v5.1 warm-prefix `.worker.md` header parsing, (b) `claude-orch-evalcmd.ps1` allowing `gen-codemap` + `check-test-ambush` while still denying arbitrary commands, (c) 3m cadence / rotation cap. Verify full selftest green on **PS 5.1 + pwsh 7** and commit + push on `agentops`. | Keep `claude-orch-selftest` 100% green with zero boundary regressions. |
