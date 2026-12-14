# EffTurboCache — Agent Engineering Control Plane & Portable Utilities

A **cross-platform portable utility layer** (Node >= 18 CLI, regex navigation codemap, `GOAL.json` ship-lock gate, local-only-by-default SQLite FTS5 memory MCP, and `6` `SKILL.md` modules) paired with a **Windows-first PowerShell 5.1 orchestration & brief-compiler rig**.

---

## Verify on a Clean Checkout First

```bash
git clone https://github.com/xellunexx/effturbocache.git
cd effturbocache
npm test          # 15/15 portable assertions (Windows / macOS / Linux)
npm run bench     # reproducible micro-benchmark (codemap, check-goal, FTS5 recall)
npm run bench:ab  # reproducible same-task A/B run (EFFTURBO_MODE=off vs on on 15 files / 40 tests)
```

On Windows PowerShell 5.1 (full orchestration rig selftests):
```powershell
powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\verify\briefs-v5-selftest\run-selftest.ps1
powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\verify\claude-orch-selftest\run-selftest.ps1
```

---

## Architecture Overview (Two Clear Layers)

| Layer | Platform Scope | What It Includes |
|---|---|---|
| **1. Portable Utility Layer** *(included in `npm pack` & skill installs)* | Windows / macOS / Linux (`Node >= 18`, `Python 3` stdlib) | `bin/effturbocache.mjs` CLI, `scripts/gen-codemap.mjs`, `mcp/rig-mem/server.py`, `skills/*/SKILL.md`, `.claude-plugin/`, `rules/`, `examples/` |
| **2. Windows Orchestration Rig** *(full `git clone` only)* | Windows PowerShell 5.1 (`WMI` jobs, `NTFS` junctions) | `briefs/check-brief-v5.ps1`, `briefs/check-brief-semantic.ps1`, `scripts/orch-tick.ps1`, `scripts/claude-orch-*.ps1`, `scripts/lane-*.ps1`, `scripts/check-test-ambush.ps1` |

---

## Core Components & Honest Trade-Offs

### 1. Compiled Briefs & Static Preflight (`briefs/`, `scripts/check-test-ambush.ps1`)
- **`check-brief-v5.ps1`:** Compiles source `.md` briefs into immutable `.worker.md` prompts with `WORKER-PREFIX-v5.md` prepended at byte `0` for uniform prompt caching, strips author-only HTML comments, verifies `STAGE.json` SHA-256 receipts (CRLF-normalized so Windows/Unix line endings hash identically), and enforces `SHELL-*.md` parity. *(Note: a shared prefix is necessary for provider KV caching, not a guarantee of hit rate across providers.)*
- **`check-brief-semantic.ps1`:** Zero-token preflight linter + SHA-256-bound `SEMANTIC.json` receipt gate on high-risk lanes (`DEPLOY`, `DESIGN`, `FIX`). Semantic review checks brief clarity; it never substitutes for technical test execution.
- **`check-test-ambush.ps1`:** Heuristic pre-flight linter (`AMB01–AMB04`) codified from recurring multi-turn failures (hard-coded counts, stale flag assertions, narrow allowlists), not a general static analyzer.

### 2. Three-Tier Test Funnel & Regex Codemap (`skills/fast-tests/`, `scripts/gen-codemap.mjs`)
- **`gen-codemap.mjs`:** Fast, zero-dep regex scanner (`~105 ms` on this repo) emitting `CODEMAP.md` start `@line` hints (functions, arrows, classes, TS interfaces/types, indented methods, routes, SQL `CREATE TABLE`, relative/dynamic imports). It is a fast Tier 0 navigation aid — not an AST indexer — and emits an explicit `WARNING: TRUNCATED` banner at the top when `--max-bytes` is hit.
- **3-Tier Test Runners (`run-turbo-warm.mjs`, `run-pytest-warm.py`):**
  - **Tier 0:** Single-file tests while coding.
  - **Tier 1 (`--impacted` / warm):** Hashes local transitive closures (`run-turbo-warm.mjs` walks nested test dirs via regex imports; `run-pytest-warm.py` uses Python AST imports with conservative bare-name sets). Both fall back to full test selection whenever `git status` fails rather than silently skipping tests.
  - **Tier 2 (`--full` / `TURBO_NO_CACHE=1`):** Uncached closeout verification once per slice.
  - **Dependencies:** `run-turbo-warm.mjs` uses Node built-ins only; `run-pytest-warm.py` is stdlib-only and uses optional `pytest-xdist` (`-n auto`) when installed (falling back sequentially otherwise); `scripts/ui-smoke.mjs` requires Playwright.

### 3. Session Orchestrator & `GOAL.json` Ship-Lock (`scripts/orch-tick.ps1`, `bin/effturbocache.mjs`)
- **`GOAL.json` (`orchestrator/goals/SCHEMA.md`):** Splits worker execution from closeout verification with explicit `machine` (`verify_cmd`), `declared` (text-only), and externally receipted `waived` tracking:
  - `effturbocache check-goal <path> [--verify] [--strict] [--require-seal]`: exits `0` on `GOAL_MET`, `2` on `SHIP_LOCKED` (rejects empty evidence, case-variant duplicate REQ IDs, shell metacharacters / CWD hijacking in `verify_cmd`, and `--strict` declaration-only claims lacking `verify_cmd`), and **`3` on `SHIP_LOCK_BYPASSED`** when `EFFTURBO_MODE=off` (ignored in `--strict`; pass `--allow-bypass` to opt into `0`).
  - **Operator-sealed manifests (`effturbocache seal-goal`):** Writes a goal manifest (`goal_sha256` + optional `EFFTURBO_WAIVER_SECRET` HMAC) outside the workspace so tampering with `verify_cmd` or deleting requirements fails closed (`GOAL_MANIFEST_MISMATCH`).
  - **External waiver receipts (`effturbocache waive`):** Self-declaring `"WAIVED_BY_OPERATOR"` inside `GOAL.json` fails closed (`WAIVER_UNVERIFIED`, exit `2`). Only an external receipt stored under `${EFFTURBO_HOME}/waivers/` bound to `pipeline`, `req_id`, requirement SHA-256, and `EFFTURBO_WAIVER_SECRET` HMAC (required under `--strict` or if signed) satisfies a waived item.
- **`orch-tick.ps1` & Claude Mirror (`scripts/claude-orch-*.ps1`):** Heartbeat polling, idle-worker stall detection (`-StallMinutes`), self-rotation caps (`-AutoRotateSelf`), WMI job-object worker containment, and `dontAsk` single-wrapper evaluator sandboxing (`orchestrator/claude-mirror.json`). `orchestrator/sidecar.json` is provided as a template (`<OPS_ROOT>`, `<WORKSPACE_ROOT>`, `<OPERATOR>`).

### 4. Process Hygiene Policy (`Rule K` — `rules/process-hygiene.md`, `effturbocache proc-audit`)
- Requires shutting down temporary runtimes, dev servers, headless browsers, and SSH tunnels (locally and on remote VMs) before closing any step (`PROCESSES: <n> stopped | <m> left running`).
- Process control is explicitly separated into three distinct guarantees:
  1. **OS-level process containment (Windows `KILL_ON_JOB_CLOSE` Job Objects — fail-closed):** `claude-worker-host.ps1` and `claude-orch-run.ps1` assign every spawned child process to a kill-on-close Job Object. If job creation or assignment fails, the child tree is terminated immediately (`Invoke-CtTaskkill`) and launch aborts (`exit 255` / `exit 1`) — never best-effort.
  2. **Process ownership (`pid:start` + ancestor-chain exclusion):** `host.json`, `worker.json`, `lane-procs.ps1`, and `effturbocache proc-audit` (`effturbocache-proc-baseline/2`) bind process snapshots to `pid:start` timestamps (Windows `CreationDate.Ticks` / POSIX `ps lstart`) to prevent PID reuse false negatives.
  3. **Heuristic process audit (`lane-procs.ps1`, `effturbocache proc-audit`):** Inspects runtime names/command lines against `--baseline/--diff` snapshots (`PROC-AUDIT CLEAN` exit `0` / `PROC-AUDIT UNSAFE` exit `1`). This is an **audit sweep, not full OS containment** — processes outside tracked runtimes or detached grandchildren require OS Job Objects for strict containment.

### 5. Local SQLite FTS5 Memory MCP (`mcp/rig-mem/server.py`) + Optional Context Mode
- **Strictly local-only by default (`allow_external_llm: false`):** Stores cross-session notes in `${EFFTURBO_HOME:-~/.effturbocache}/rig.sqlite3` with WAL + FTS5 BM25 recall (`0.44 ms` median across 100 entries in local micro-bench).
- **`rig_consolidate` privacy boundary:** Even if `GEMINI_API_KEY` or `ANTHROPIC_API_KEY` exist in the environment, external APIs are **never** contacted unless explicitly opted in via `allow_external_llm: true` or `EFFTURBO_ALLOW_EXTERNAL_LLM=1` (uses `x-goog-api-key` header, never URL query params). By default it tries local Ollama (`127.0.0.1:11434`) when `local_ollama_fallback: true` and falls back to offline deterministic summarization.
- Pairs orthogonally with [`mksglu/context-mode`](https://github.com/mksglu/context-mode) (requires Node `>= 24.15.0`) for in-session tool output compression.

### 6. Global On/Off Toggle (`effturbocache toggle`) & Live A/B Harness
- Toggle the harness globally or per-environment without uninstalling:
  - `effturbocache toggle off` / `effturbocache toggle on` / `effturbocache toggle status` (or set `EFFTURBO_MODE=off` / `EFFTURBO_DISABLED=1`).
  - Pass `--force` to run `codemap` or `check-goal` explicitly while toggled off.
  - On the Windows PowerShell rig, `scripts/rig-toggle.ps1 -Action off|on|status` switches the session orchestrator and syncs `~/.effturbocache/mode.json`.
- **Run a real live LLM A/B test on the same fixture (`bench/fixture-ledger`):**
  ```bash
  node scripts/bench-ab-live.mjs --dry-run              # validates sandboxes & baseline fail (0 tokens)
  node scripts/bench-ab-live.mjs --live --out report.json  # runs Claude CLI on arm-off vs arm-on and grades both
  ```

---

## Reproducible Verification vs Author-Environment Observations

- **Reproducible in this repo (`npm run bench:ab`, 15 source files / 10 test files / 40 baseline tests):**
  - Same task: fix an inclusive `>= $1000` tax bug, add `GET /api/v1/reports/tax-summary` to `ROUTES`, and resolve an affected route-count contract assertion (`test/integration/contract-trap.test.mjs`).
  - **Scope of proof:** This deterministic benchmark proves reduced file-discovery reads and fewer test-file executions on the fixed 15-file fixture scenario (and `bytes/4` values are rough byte ratios, not provider-billed tokens). It does **not** automatically prove identical savings across arbitrary repositories, lower end-to-end LLM dollar spend across all models, or higher answer quality — establishing those claims requires multi-task live A/B runs via `scripts/bench-ab-live.mjs` measuring input/cached/output tokens, evaluator overhead, wall-clock duration, and pass rates.

| Metric | Arm A (`EFFTURBO_MODE=off`) | Arm B (`EFFTURBO_MODE=on`) | Measured Delta |
|---|---:|---:|---:|
| **Discovery Reads (files)** | `25` | `6` | **`-76.0%`** |
| **Discovery Read Size** | `24,788 B` (`~6,197` est. bytes/4) | `6,353 B` (`~1,589` est. bytes/4) | **`-74.4%`** |
| **Pre-Flight Trap Caught** | `false` (`1` surprise test fail) | `true` (`contract-trap.test.mjs`) | **`0` surprise fails** |
| **Test File Executions** | `30` (`3x` full suite) | `16` (`1` Tier 0 + `5` Tier 1 + `10` Tier 2) | **`-46.7%`** |
| **Test Wall-Clock (ms)** | `1,003.4 ms` | `896.6 ms` | `-10.6%` *(noise on small suite)* |
| **End-to-End Script Wall (ms)** | `1,069.6 ms` | `3,103.8 ms` | `+190.2%` *(incl. codemap/proc-audit/check-goal)* |
| **Ship & Hygiene Gates** | unverified | `check-goal --verify --strict` + `proc-audit CLEAN` | **PASS** |

- **Additional reproducible checks:**
  - `npm test`: `15/15` cross-platform assertions (`doctor`, `codemap`, `check-goal --verify`, `proc-audit` `pid:start` + PID-reuse guard, `rig-mem` privacy boundary + Ollama mock, `npm pack`, `toggle on/off/status` with `exit 3` bypass, `bench:ab`, `bench:ab:live --dry-run`, `ui-smoke` traversal/sibling-prefix/symlink checks, corrupt/duplicate-ID fault injection, external waivers + `--strict`, Worker-1 security regressions `seal-goal`/`shell:false`/CWD hijack, and Worker-4 warm-cache depth-3/delete/nested-dir/hub soundness).
  - `npm run bench`: `codemap` (`~106–155 ms`), `check-goal` (`~42–63 ms`), `rig-mem` FTS5 recall (`0.40 ms` median over stdio RPC on 100 rows).
  - `verify/briefs-v5-selftest/run-selftest.ps1`: `22/22` passing cases on Windows PowerShell 5.1.
  - `briefs/semantic-review/tests/run-semantic-tests.ps1`: semantic gate preflight suite on Windows PowerShell 5.1.
  - `verify/claude-orch-selftest/run-selftest.ps1`: `48/48` passing assertions on Windows PowerShell 5.1 (including `T45` fail-closed kill-on-close fault injection).
- **Author-environment telemetry (not independently reproducible from this repo):**
  - Logged via `scripts/rig-scorecard.ps1` on private client projects whose transcripts cannot be published: across a 12-hour window, early baseline turns (`n=4`) vs later mature turns (`n=7`) saw `-52.5%` peak context (`377K -> 179K`) and `-57.2%` uncached input; 8 auto-rotated orchestrator cycles vs 1 unrotated session saw `-80.1%` peak context (`494K -> 98.5K`). Methodological caveats: small unequal sample sizes (`n=4` vs `n=7`, `n=1` vs `n=8`), heartbeat tick overhead is not netted out, and a separate private `35m -> 125s` Python test speedup combined `pytest-xdist` parallelization with Tier 0/1 impacted selection.

---

## Quick Install

**Claude Code Plugin (Portable Skills + `effturbocache-mem` MCP):**
```bash
claude plugin marketplace add xellunexx/effturbocache
claude plugin install effturbocache@effturbocache
```

**Vercel `skills.sh` (Claude Code / Cursor / Codex / Antigravity):**
```bash
npx skills add xellunexx/effturbocache
```

**Manual MCP (`mcp_config.json`):**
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

## License

[MIT](LICENSE)
