# Semantic Profile: DEPLOY (AgentOps v5 — HIGHEST SCRUTINY)

A `SEMANTIC_PASS` NEVER substitutes for Xel's explicit `Deploy allowed: yes (Xel, YYYY-MM-DD HH:mm)` authorization.

1. **Explicit Authorization:** Named operator authorization with local timestamp present and matching the exact target environment & commit/change set (missing or mismatched -> `BLOCKER`).
2. **Exact Target & Preflight:** Target environment, exact commit SHA, and clean-checkout precondition (`lane-setaside.ps1` for foreign uncommitted files) explicitly specified.
3. **Backup & Rollback:** Explicit backup step, rollback trigger, and verified restore procedure (`lane-setaside.ps1` restore + byte-identical `git status` proof).
4. **Blast Radius & Health Check:** Concrete post-deploy health check command with observable pass/fail criteria (e.g., HTTP 200, version match, process check) and failure escalation path.
5. **No Improvised Recipes:** Bound strictly to `<OPS>\maps\<project>\ENV.md` Deploy section; zero ad-hoc commands or secret exposure.
6. **Zero-Orphan Process Hygiene (Rule K):** Only the final delivered product `.exe`/service explicitly launched by the sanctioned deploy recipe may remain running; every helper shell, builder, shim, or test process must be shut down and reported (`PROCESSES: ...`).
