# Semantic Profile: REVIEW (AgentOps v5)

1. **Exact Target:** Commit/branch/worktree and exact review artifact(s) named.
2. **Read-Only Scope:** Zero tracked-file edits on `<WORK>`; all writes stay in `<LANE>`.
3. **Independent Verification:** Brief requires reproducing author claims on old & new code, an independent sampling probe, and a mutation check (plausible nonsense must fail new tests).
4. **Verdict Contract:** Explicit `VERDICT: INSTALL` vs. `VERDICT: FIX FIRST` threshold criteria stated so verdict is objective, not subjective.
5. **Honest Evidence:** Distinguishes confirmed defects (`KNOWN`) from risks (`ASSUMED`) and suggestions (`INFO`); forbids claims about uninspected files.
