---
name: opera-conductor
description: Run multi-turn AI coding pipelines using a structured GOAL.json Libretto, per-turn requirement verification, mechanical SHIP_LOCK blocking premature deploys, stalled-worker recovery, and periodic coordinator self-rotation to prevent context rot.
---

# Opera Conductor — Turn-Per-Item Orchestration (`opera-conductor`)

Coordinate multi-turn feature delivery without losing sight of the finished user outcome.

## 4 Conductor Invariants

1. **The Libretto (`agentops-goal/1` `GOAL.json`):**
   - Every multi-turn pipeline maintains an `orchestrator/goals/<pipeline>.json` file tracking `REQ-01..REQ-N`, their `owner_turn`, concrete `acceptance_check`, `status` (`PENDING | IN_PROGRESS | VERIFIED | FAILED_VERIFY | WAIVED_BY_OPERATOR`), and observed `evidence`.
   - Validate schema & lock status anytime with:
     ```bash
     effturbocache check-goal orchestrator/goals/<pipeline>.json
     ```
2. **Per-Turn REQ Verification Gate (`tN -> tN+1`):**
   - Before closing turn `tN` and launching `tN+1`, verify **every** `REQ-XX` assigned to `tN` against its `acceptance_check` using concrete proof (commit SHA, unit/integration counts, HTTP `200`, headless browser smoke).
   - Stamp `VERIFIED` + evidence, or `FAILED_VERIFY` -> block advancing and dispatch a targeted fix turn (`tNb`).
3. **Mechanical `SHIP_LOCK`:**
   - While any requirement is unverified (and not explicitly waived by the operator), `effturbocache check-goal` exits non-zero (`SHIP_LOCKED`).
   - Never declare `READY TO SHIP` or trigger deploy steps until **100% of `REQ-01..REQ-N`** are `VERIFIED` (`GOAL_MET`, exit `0`).
4. **Dead-Worker Watchdog & Coordinator Hygiene:**
   - If an idle worker has no `HANDOFF.md` after `>= 10` minutes, recover its finished commits/diffs from disk and launch a continuation turn (`tNb`).
   - Rotate the coordinator session proactively (`~160K` tokens or `20` tool calls) and persist durable rulings/ship SHAs in `rig-mem` (FTS5 local memory) so fresh rotations start smart in `< 2 ms`.
