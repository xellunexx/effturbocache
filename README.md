# EffTurboCache

[![CI](https://github.com/xellunexx/effturbocache/actions/workflows/ci.yml/badge.svg)](https://github.com/xellunexx/effturbocache/actions/workflows/ci.yml)
*(CI runs on `ubuntu-latest` + `windows-latest`; an immediate ~4s pre-step failure indicates a GitHub runner/billing hold — runner unavailable — not a code regression.)*

**EffTurboCache is a modular agent workflow toolkit that cuts repeated test runs and blind repository reads, enforces mechanical completion and process-hygiene gates, and pairs lightweight Tier 0 symbol navigation with a local SQLite FTS5 memory server — it is not a provider-side prompt cache.**

---

## Pick Your Use Case & 60-Second Setup

Choose only the module your environment needs (see [`MODULES.md`](MODULES.md) for full schemas, version contracts, and separate owner test suites):

| If you want… | Install / Run | Platform |
|---|---|---|
| **A. Portable CLI + Selective Tests + Ship-Lock** (`codemap`, `check-goal`, `proc-audit`, `toggle`) | `git clone https://github.com/xellunexx/effturbocache.git && cd effturbocache` | Windows / macOS / Linux (`Node >= 18`) |
| **B. Local SQLite FTS5 Memory MCP** (`effturbocache-mem`) | `node bin/effturbocache.mjs mcp-mem` (requires `Python 3` stdlib) | Windows / macOS / Linux |
| **C. Portable Agent Skills Pack** (`fast-tests`, `codemap`, etc.) | `npx skills add xellunexx/effturbocache` or `claude plugin marketplace add xellunexx/effturbocache && claude plugin install effturbocache@effturbocache` | Claude Code / Cursor / Codex / Antigravity |
| **D. Full Windows Worker Orchestrator** *(optional)* | Use `briefs/`, `scripts/orch-tick.ps1`, `scripts/claude-orch-*.ps1` from full clone | Windows PowerShell 5.1 only |

### Minimal Portable Verification (Copy-Paste)
```bash
git clone https://github.com/xellunexx/effturbocache.git
cd effturbocache
npm run doctor
npm test
```

Expected output:
```text
EFFTURBO DOCTOR
node              PASS   v22.x / v26.x
python_fts5       PASS   ...
codemap           PASS   ...
skills            PASS   6 skills
manifests         PASS   valid JSON + checksums
...
[PASS] doctor
...
BENCH-AB PASS
Ran 3 tests in 0.37s -> OK
```

### Uninstall / Reset
- Remove any `.mcp.json` entry or global npm link (`npm uninstall -g effturbocache`), and delete `${EFFTURBO_HOME:-~/.effturbocache}` (`mode.json`, `waivers/`, `seals/`, `rig.sqlite3`) to reset all local state cleanly.
- Temporarily bypass without uninstalling via `node bin/effturbocache.mjs toggle off` (restored via `toggle on`; `--strict` or `seal-goal --require-seal` still enforce `exit 3` unless `--allow-bypass` is explicitly passed).

---

## Clear Module & Mechanism Boundaries

| Category | Tools / Modules | What It Actually Does | What It Does **Not** Promise |
|---|---|---|---|
| **Reduces Repeated Work** | `skills/fast-tests/templates/run-turbo-warm.mjs`, `run-pytest-warm.py`, `scripts/bench-multi.mjs` | Runs only impacted tests (local import closure / Python AST graph) while editing, skips unchanged passing suites via SHA-256 closure hashes, then forces `--full` uncached verification at closeout (`optional pytest-xdist` for Python parallelization). | Does **not** measure or guarantee provider KV prompt-cache savings unless verified directly from live API telemetry (`scripts/bench-ab-live.mjs`). |
| **Enforces Workflow & Verification Rules** | `bin/effturbocache.mjs` (`check-goal`, `seal-goal`, `waive`, `proc-audit`), `rules/process-hygiene.md`, *(optional Windows rig: `briefs/`, `claude-orch-*.ps1`)* | Separates self-declared status from machine-executed `verify_cmd` (`shell:false`, `--strict`), seals manifests outside the repo (`seal-goal`), requires external HMAC-signed operator waivers (`effturbocache waive`), and checks `pid:start` baselines (`proc-audit`). | `proc-audit` is an audit sweep of runtime names, **not** kernel containment; OS-level fail-closed `KILL_ON_JOB_CLOSE` containment requires the Windows orchestrator module. |
| **Navigation & Local Memory Only** | `scripts/gen-codemap.mjs`, `mcp/rig-mem/server.py`, `skills/*/SKILL.md` | Zero-dep regex symbol/route scanner emitting start `@line` `CODEMAP.md` hints (with explicit `WARNING: TRUNCATED` when capped); local SQLite WAL + FTS5 BM25 memory server (`effturbocache-mem`). | `codemap` is Tier 0 regex navigation (not an AST compiler). `rig-mem` never calls external LLM APIs unless explicitly opted in (`allow_external_llm: true` or `EFFTURBO_ALLOW_EXTERNAL_LLM=1`). |

---

## Memory Editing, Collisions & Recovery (`mcp/rig-mem/server.py`)

`rig_remember` derives a deterministic 16-hex ID from `sha256(lower(project) | lower(kind) | lower(title))`:
- **Explicit edit vs. create modes:**
  - `mode="upsert"` *(default)*: creates a new note or replaces an existing note with the same `(project, kind, title)` and returns `replaced: true|false`.
  - `mode="create"`: fails with an explicit collision error if the title already exists — pass `allow_duplicate=true` to store a distinct parallel entry under a unique salted ID.
  - `mode="update"`: updates an existing record and fails if no matching record exists.
- **Privacy boundary:** strictly local SQLite WAL (`busy_timeout=15000` + `BEGIN IMMEDIATE` serialization). `rig_consolidate` tries local Ollama (`127.0.0.1:11434`) and falls back to offline deterministic digests; cloud APIs are disabled unless `allow_external_llm=true` or `EFFTURBO_ALLOW_EXTERNAL_LLM=1`.
- **Backup, Export & Restore:**
  - `rig_backup(dest_path)`: online SQLite `Connection.backup()` + `PRAGMA integrity_check` + atomic `os.replace`.
  - `rig_export(dest_path)`: portable `effturbocache-mem-export/1` JSON snapshot with SHA-256 verification.
  - `rig_restore(source_path, mode="merge"|"replace")`: transactional restore from `.sqlite3` backup or `.json` export with automatic FTS5 rebuild (`test_rig_mem.py` tests title collisions, 4-process concurrent writers, and interrupted-write corruption recovery).

---

## Reproducible Multi-Fixture Benchmark (`npm run bench:multi`)

Unlike the single-fixture `npm run bench:ab` regression check (`bench/fixture-ledger`), `npm run bench:multi` evaluates **3 distinct repositories** across `3` repeated cold temp-repo runs each (Node API service, 4-package Node ESM monorepo, and Python `unittest` service using `run-pytest-warm.py` AST selection).

Measured on Windows (Node `v26.8.1`, Python `3.12`, `--runs 3`):

| Fixture (`runs=3`) | Pass Rate | Discovery Reads (ON vs OFF) | Read Size *(est. bytes/4 ratio)* | Selected vs Full Test Runs | Test Wall Median `(min..max)` ON vs OFF | Tool Overhead Median `(min..max)` | Total Elapsed Median ON vs OFF |
|---|---:|---:|---:|---:|---:|---:|---:|
| **`fixture-ledger`** *(Node API, 15 src / 10 tests)* | `3/3` | `4 / 25` | `5,145 B` vs `24,788 B` (`-79.2%`) *(~1,287 vs ~6,197 bytes/4)* | `15 / 20` (`-25.0%`) | `1004.3 ms` `(957.1..1891.5)` vs `787.1 ms` `(760.2..932.8)` | `408.4 ms` `(342.1..536.9)` | `1415.4 ms` vs `788.9 ms` |
| **`node-monorepo-36`** *(4-pkg ESM, 36 src / 18 tests)* | `3/3` | `3 / 54` | `3,078 B` vs `6,269 B` (`-50.9%`) *(~770 vs ~1,568 bytes/4)* | `22 / 36` (`-38.9%`) | `591.6 ms` `(582.9..2190.4)` vs `629.0 ms` `(620.8..1002.6)` | `423.5 ms` `(328.2..538.4)` | `1018.7 ms` vs `633.7 ms` |
| **`python-service-24`** *(Python AST, 24 src / 12 tests)* | `3/3` | `3 / 42` | `2,294 B` vs `3,728 B` (`-38.5%`) *(~574 vs ~932 bytes/4)* | `15 / 24` (`-37.5%`) | `341.7 ms` `(316.1..344.6)` vs `468.1 ms` `(410.8..532.9)` | `863.2 ms` `(746.3..876.4)` | `1208.2 ms` vs `471.7 ms` |

**Honest takeaway:** On sub-second micro-suites, subprocess overhead (`codemap` + AST selector + `check-goal --verify --strict`: `~408–863 ms`) makes ON *total wall-clock* slower than running 12 tiny local unit tests directly — the gains on small repos are `38.5%–79.2%` fewer discovery bytes read into context, `25.0%–38.9%` fewer test executions, and deterministic ship-lock enforcement. For live model-billed input/cached/output token measurements, run `node scripts/bench-ab-live.mjs --live`.

---

## Running All Owner Test Suites

```bash
npm test              # Portable CLI, ship-lock/waiver security, UI static server, pack, AND rig-mem concurrency/recovery tests
npm run test:pack     # Verifies npm package file allowlist cleanly
npm run bench         # Micro-benchmark (codemap, check-goal, 100-row FTS5 recall latency)
npm run bench:ab      # Fast single-fixture A/B regression check (fixture-ledger)
npm run bench:multi   # Multi-fixture 3x3 reproducible benchmark (outputs --json report optionally)
```

Optional Windows PowerShell 5.1 Orchestration Rig selftests:
```powershell
powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\verify\briefs-v5-selftest\run-selftest.ps1
powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\briefs\semantic-review\tests\run-semantic-tests.ps1
powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\verify\claude-orch-selftest\run-selftest.ps1
```

## License

[MIT](LICENSE)
