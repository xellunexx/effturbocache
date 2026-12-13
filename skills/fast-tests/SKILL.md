---
name: fast-tests
description: Mandatory engineering rules for writing, editing, or reviewing any test file, test harness, or test runner across all projects. Enforces parallel safety, sub-second execution budgets, zero hardcoded ports, zero raw wall-clock sleeps, fast test-mode crypto/DB, and automated check-fast-tests.ps1 verification.
---

# Fast & Parallel-Safe Tests (`fast-tests`)

## Core Principle
A slow test suite destroys iteration speed and burns token/quota budgets. On this 14-core / 20-thread machine, **every full test suite must run in seconds, never minutes**, without weakening or skipping a single assertion.

## Hard Rules (Enforced by `C:\Users\ochak\agentops\scripts\check-fast-tests.ps1`)

| Code | Rule | Bad (Forbidden) | Good (Required) |
|---|---|---|---|
| **FT01** | **Zero hardcoded ports** | `app.listen(8080)`, `port=5000` | `app.listen(0, '127.0.0.1')` and read `server.address().port` |
| **FT02** | **No raw wall-clock sleeps `>= 1000ms`** | `await new Promise(r => setTimeout(r, 3000))`, `time.sleep(2)` | Inject a fake/controllable clock, pass a short `timeoutMs: 80–200`, or poll every `10–20ms` until condition |
| **FT03** | **Never serialize runners** | `for (f of files) spawnSync(...)`, `--test-concurrency=1` | Parallel worker pool (`run.mjs` turbo, `--test-concurrency=12`, `pytest -n auto --dist loadscope`) |
| **FT04** | **No production-cost KDF/hashing in unit fixtures** | `generate_password_hash(pw)` (scrypt `N=32768`), default `scryptSync` per test | Use project fast-hash test flag (`SYNCHRO_FAST_HASH=1`, `method='pbkdf2:sha256:1000'`); keep **1** dedicated test asserting production defaults |
| **FT05** | **No live Office COM / cold browsers per test** | Calling Word COM (`win32com`) or launching Chromium per test case | Stub external PDF/COM converters on non-render tests (`DOCAUTOMATE_NO_PDF_COM=1`), isolate real COM into `@pytest.mark.com`, share 1 worker-scoped browser |
| **FT06** | **100% parallel process isolation** | `process.chdir()`, `os.chdir()`, writing to real `HOME`/`USERPROFILE` or shared repo paths | Pass explicit `cwd`, isolate `HOME`/`USERPROFILE`/`TMP` to `mkdtempSync` / `tmp_path`, clean up in `finally` |
| **FT07** | **Never disable runtime compile caches** | `python -B`, unset `NODE_COMPILE_CACHE` | Keep `NODE_COMPILE_CACHE` set; use `PYTHONPYCACHEPREFIX` outside `<WORK>` instead of `-B` |
| **FT08** | **Never leak open timers/handles (`node:vm` / servers)** | Passing bare `setInterval` into `vm.createContext(...)` or hiding hangs with `process.exit(0)` | Wrap vm timers with `unref` (`(...a) => { const t = setInterval(...a); t.unref?.(); return t; }`) and close every server/child in `finally` |

## Additional Speed Disciplines
1. **Direct import over subprocess:** Never spawn `node` or `python` just to unit-test a pure function. Import the module directly. Spawn child processes **only** when testing CLI parsing, IPC, signals, or process-tree killing.
2. **In-memory / no-fsync SQLite for unit tests:** Use `:memory:` or `PRAGMA synchronous=OFF; PRAGMA journal_mode=MEMORY;` in test fixtures (keep **1** dedicated persistence/crash-recovery test on disk).
3. **Tag real timing-budget assertions:** If a test asserts a real wall-clock threshold (e.g. `ms <= 100`), add `// @load-sensitive` at line 1 so `run.mjs` places it in the quiet concurrency-1 tail wave automatically.
4. **Warm Cache & 3-Tier Test Funnel (Rules J7 & J8):**
   - **Tier 0 (While editing, `<1s`):** Run ONLY the 1 test file (or `--test-name-pattern` / `-k`) covering the exact file you just modified. NEVER run full `npm test` / `pytest` mid-edit.
   - **Tier 1 (Item checkpoints, `1–5s`):** Run deterministic impacted-closure tests via `C:\Users\ochak\agentops\skills\fast-tests\templates\run-turbo-warm.mjs --impacted` (Node) or `run-pytest-warm.py --impacted` (Python), or default warm-cache mode (`.turbo-cache.json` SHA-256 dependency closure). Unchanged passing tests are skipped mathematically rather than by LLM guesswork.
   - **Tier 2 (Closing `lane-verify.ps1`, ONCE):** `lane-verify.ps1` automatically sets `TURBO_NO_CACHE=1` so the final full-suite gate executes 100% of tests fresh (pass `-SkipFocusedWhenFull` when `-FullTestCmd` already includes the focused tests so they don't run twice).
   - For TypeScript projects, pass `--incremental --tsBuildInfoFile "<LANE>\out\tsc.tsbuildinfo"` during inner loops so repeat typechecks drop from ~8s to **< 1s**.
   - Keep child worker processes at `PRIORITY_BELOW_NORMAL` so parallel waves never freeze interactive desktop/voice workloads.
5. **Target runtime budget:**
   - Standard unit test file: **`<= 1.5s`**
   - Heavy integration / process-tree file: **`<= 4.0s`**
   - Anything slower requires explicit justification (`fast-test-allow: <reason>`) or splitting.

## Verification Gate (Mandatory Before DONE)
Before finishing any item that adds or edits a test file, run:
```powershell
powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\Users\ochak\agentops\scripts\check-fast-tests.ps1" -Work "<WORK>" -ChangedOnly
```
If any `FT01`–`FT07` violation triggers, fix the test (do not waive unless the test's entire purpose requires it, e.g., testing a real OS timeout or real production scrypt default).
