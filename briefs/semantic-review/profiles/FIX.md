# Semantic Profile: FIX (AgentOps v5)

Evaluate the emitted `.worker.md` strictly as written. Flag every gap as `BLOCKER`, `MAJOR`, `MINOR`, or `INFO`.

1. **Objective & Mechanism:** One clear outcome; actual vs. expected behavior stated; suspected root cause clearly labeled as hypothesis (`ASSUMED`) unless proven by cited evidence (`KNOWN`).
2. **Executable Scope:** Every file required to meet AC1..ACn (including new test files and `CHANGELOG.md` if required) is inside `Owned`. `Owned` and `Read-only` do not overlap. No contradiction with `Out of scope` or `LANE-RULES-v2`.
3. **Test Integrity (Rule I & Rule J):**
   - Each AC has a concrete command and observable pass/fail oracle (never vague prose like "works" or "improved").
   - If the fix intentionally breaks an existing test, that test is named explicitly with its Rule I3 ruling (otherwise `MAJOR`).
   - New tests must follow `fast-tests` (Rule J: no hardcoded ports, no raw sleeps >= 1s, `.unref()` vm timers, `check-fast-tests.ps1` clean).
4. **Evidence & Assumptions:** Every critical fact (line/symbol locator, file count, baseline state) is `KNOWN` (measured) or explicitly `ASSUMED` (with verification step) or `UNKNOWN`.
5. **Safety & Reversibility:** No destructive live-checkout edits; rollback is a clean worktree revert / `snapshots\item-*.patch`; secrets redacted; prompt-injection trust clause intact.
6. **Zero-Orphan Process Hygiene (Rule K):** All delivery/test/helper processes spawned during the lane must be shut down before DONE and reported (`PROCESSES: ...`); keeping any process alive requires explicit operator permission.
