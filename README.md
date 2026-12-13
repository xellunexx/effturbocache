# EffTurboCache — Agent Engineering Control Plane & Portable Utilities

A **cross-platform portable utility layer** (Node >= 18 CLI, regex navigation codemap, `GOAL.json` ship-lock gate, local-only-by-default SQLite FTS5 memory MCP, and `6` `SKILL.md` modules) paired with a **Windows-first PowerShell 5.1 orchestration & brief-compiler rig**.

---

## Verify on a Clean Checkout First

```bash
git clone https://github.com/xellunexx/effturbocache.git
cd effturbocache
npm test        # 7/7 portable assertions (Windows / macOS / Linux)
npm run bench   # reproducible local micro-benchmark (codemap, check-goal, FTS5 recall)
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
- **`GOAL.json` (`orchestrator/goals/SCHEMA.md`):** Splits worker execution from closeout evaluation. `effturbocache check-goal <path> [--verify]` refuses empty `evidence` (`UNVERIFIED_NO_EVIDENCE`), accepts operator waivers (`WAIVED_BY_OPERATOR`), and with `--verify` executes registered `verify_cmd` acceptance commands directly before reporting `GOAL_MET` vs `SHIP_LOCKED` (exit `2`).
- **`orch-tick.ps1` & Claude Mirror (`scripts/claude-orch-*.ps1`):** Heartbeat polling, idle-worker stall detection (`-StallMinutes`), self-rotation caps (`-AutoRotateSelf`), WMI job-object worker containment, and `dontAsk` single-wrapper evaluator sandboxing (`orchestrator/claude-mirror.json`). `orchestrator/sidecar.json` is provided as a template (`<OPS_ROOT>`, `<WORKSPACE_ROOT>`, `<OPERATOR>`).

### 4. Process Hygiene Policy (`Rule K` — `rules/process-hygiene.md`, `effturbocache proc-audit`)
- Requires shutting down temporary runtimes, dev servers, headless browsers, and SSH tunnels (locally and on remote VMs) before closing any step (`PROCESSES: <n> stopped | <m> left running`).
- **Portable verification:** Run `effturbocache proc-audit --baseline .tmp/procs.json` before starting work and `effturbocache proc-audit --diff .tmp/procs.json` at closeout (exits `0` on `PROC-AUDIT CLEAN`, `1` on `PROC-AUDIT UNSAFE`).
- **Windows lane enforcement (`lane-procs.ps1`):** Tracks PID + creation ticks and command-line scope. Honest limitation: substring matching alone can miss servers launched solely via CWD or detached grandchildren — prefer `--baseline/--diff` or OS job objects where strict containment matters.

### 5. Local SQLite FTS5 Memory MCP (`mcp/rig-mem/server.py`) + Optional Context Mode
- **Strictly local-only by default (`allow_external_llm: false`):** Stores cross-session notes in `${EFFTURBO_HOME:-~/.effturbocache}/rig.sqlite3` with WAL + FTS5 BM25 recall (`0.44 ms` median across 100 entries in local micro-bench).
- **`rig_consolidate` privacy boundary:** Even if `GEMINI_API_KEY` or `ANTHROPIC_API_KEY` exist in the environment, external APIs are **never** contacted unless explicitly opted in via `allow_external_llm: true` or `EFFTURBO_ALLOW_EXTERNAL_LLM=1` (uses `x-goog-api-key` header, never URL query params). By default it tries local Ollama (`127.0.0.1:11434`) when `local_ollama_fallback: true` and falls back to offline deterministic summarization.
- Pairs orthogonally with [`mksglu/context-mode`](https://github.com/mksglu/context-mode) (requires Node `>= 24.15.0`) for in-session tool output compression.

---

## Reproducible Verification vs Author-Environment Observations

- **Reproducible in this repo:**
  - `npm test`: `7/7` cross-platform assertions (`doctor`, regex `codemap` + truncation warning, `check-goal --verify` + empty-evidence rejection, `proc-audit --baseline/--diff` orphan detection, `rig-mem` cloud-key isolation + local Ollama mock, `npm pack --dry-run`).
  - `npm run bench`: `codemap` (`~106 ms` CLI spawn on this repo -> `4,767 B`), `check-goal` (`~42 ms` CLI spawn), `rig-mem` FTS5 recall (`0.44 ms` median, `0.63 ms` max over stdio RPC on 100 rows).
  - `verify/briefs-v5-selftest/run-selftest.ps1`: `22/22` passing cases on Windows PowerShell 5.1.
  - `verify/claude-orch-selftest/run-selftest.ps1`: `47/47` passing assertions on Windows PowerShell 5.1.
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
