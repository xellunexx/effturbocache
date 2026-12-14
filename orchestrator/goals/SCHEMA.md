# `agentops-goal/1` Schema (`orchestrator/goals/<pipeline>.json`)

The **Opera Libretto**: one JSON file per multi-turn pipeline capturing every concrete requirement (`REQ-01..REQ-N`) that defines the finished product. The Orchestrator (Conductor) reads this file on every tick and verifies each turn's assigned `REQ`s before advancing or unlocking `READY TO SHIP`.

## Fields
- `schema`: MUST be `"agentops-goal/1"`.
- `pipeline`: Pipeline identifier matching `Get-PipelineName` (e.g., `"acme-billing"`).
- `project`: Project key in `orchestrator/state.json`.
- `human_outcome`: One-to-two sentences describing the observable finished product outcome.
- `distilled_by`: `"client_spec"` (extracted 1-to-1 from explicit client requirements) or `"coordinator_simplified"` (distilled into 3-8 concrete items when the operator did not supply a technical spec).
- `updated_utc`: ISO-8601 UTC timestamp of the last verification update.
- `requirements`: Ordered array of requirement objects:
  - `id`: `"REQ-01"`, `"REQ-02"`, ...
  - `title`: Short imperative title.
  - `source`: Provenance (spec section, doc, or prompt).
  - `acceptance_check`: Concrete, verifiable condition (command, HTTP check, browser assertion, or artifact).
  - `owner_turn`: Assigned turn tag (e.g., `"t1"`, `"t2"`, `"t3"`).
  - `status`: `"PENDING"` | `"IN_PROGRESS"` | `"VERIFIED"` | `"FAILED_VERIFY"` | `"WAIVED_BY_OPERATOR"`.
  - `evidence`: Short proof string (commit SHA, test count, HTTP status, live artifact) once verified, else `""`.

## Mechanical Ship Lock & Trust Model
- `ShipLocked` is `$true` whenever ANY requirement has a status other than `"VERIFIED"` or externally receipted `"WAIVED_BY_OPERATOR"` (or if JSON fails to parse).
- **`VERIFIED` vs `DECLARED` vs `WAIVED`:** Under `effturbocache check-goal --verify --strict`, requirements MUST pass a runnable `verify_cmd` (`machine`); text-only `evidence` counts only as `declared` and is refused in strict mode (`UNVERIFIED_DECLARATION_ONLY`).
- **External Operator Waivers (`effturbocache waive`):** Setting `"status": "WAIVED_BY_OPERATOR"` inside `GOAL.json` NEVER unlocks `SHIP_LOCK` by itself (`WAIVER_UNVERIFIED`). Operators issue an external receipt stored under `${EFFTURBO_HOME}/waivers/` (bound to `pipeline`, `req_id`, SHA-256 of the requirement fields, and optional HMAC-SHA256 via `EFFTURBO_WAIVER_SECRET`).
- While `SHIP_LOCKED` (`exit 2`) or `SHIP_LOCK_BYPASSED` (`exit 3` when `EFFTURBO_MODE=off` without `--allow-bypass`), the Orchestrator MUST refuse `READY TO SHIP`.
