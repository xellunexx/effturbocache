---
name: brief-v5
description: Compile warm-cache AgentOps v5.1 worker briefs with byte-0 static prefixes, STAGE.json environment/SHA receipts, Rule 0 goal distillation, and pre-flight anti-ambush checks before launching multi-turn AI coding workers.
---

# Delegation Briefs v5.1 (`brief-v5`)

Use this skill whenever delegating non-trivial implementation, debugging, design, review, or deploy work to an autonomous worker agent.

## Core Discipline

1. **Rule 0 — Distill the Goal First (`GOAL.json` Libretto):**
   - If the user provided an explicit technical requirements list, map every item 1-to-1 into `REQ-01..REQ-N` in `orchestrator/goals/<pipeline>.json` (`distilled_by: "client_spec"`).
   - If there is NO formal technical spec, simplify and distill the human outcome into `3–8` concrete, observable `REQ-01..REQ-N` items (`distilled_by: "coordinator_simplified"`) with exact `acceptance_check`s before dispatching Turn 1.
2. **Stage Before Writing the Brief (`STAGE.json`):**
   - Pin `<BASE>` commit SHA, exact write-ownership set (`owned`), target runtime paths, and baseline passing counts so the worker never wastes tokens rediscovering environment facts.
3. **Byte-0 Warm KV Cache Prefix (`WORKER-PREFIX-v5.md`):**
   - Keep immutable rules, shell recipes, and discipline digests identical at byte `0` across all compiled `.worker.md` briefs so parallel workers share warm LLM prompt caches.
4. **Target `@line` Symbols via `CODEMAP.md`:**
   - Generate or refresh `CODEMAP.md` (`effturbocache codemap --root <repo>`) first and point workers to exact function/route/table names rather than instructing them to read full source trees.
5. **Pre-Flight Quality & Anti-Ambush Gates:**
   - Validate syntax & receipts (`check-brief-v5.ps1`), run semantic non-vagueness + ownership overlap check (`check-brief-semantic.ps1`), and scan read-only legacy tests (`check-test-ambush.ps1`) so hard-coded count/flag traps are pre-authorized cleanly instead of surprising workers mid-turn.
   - Require concrete `AC1..ACn` rows (exact command + expected exit/output) and an explicit `Out of scope` section.

## Cross-Platform Helpers
- Scaffold a Libretto goal: `effturbocache init-goal --pipeline <slug> --outcome "<goal>"`
- Check goal completion / ship lock: `effturbocache check-goal <path-to-goal.json>`
- Sanitized examples: see `examples/example-brief-v5.md` and `examples/example-goal.json` in this package.
