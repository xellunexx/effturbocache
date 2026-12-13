# Semantic Profile: DESIGN (AgentOps v5)

1. **Problem & Constraints:** Clear problem statement, intended users/callers, explicit non-goals, and fixed decisions/invariants.
2. **No Unchecked Premise:** Every architectural constraint or baseline measurement is cited as `KNOWN` or explicitly flagged `ASSUMED`/`UNKNOWN` (never silently treated as proven).
3. **Options & Trade-offs:** Brief requires `>= 2` concrete architectural options with explicit trade-offs, chosen option + rationale, and blast-radius/risks.
4. **Adversarial Test Plan & Sliceability:** Requires an adversarial test plan (oracles challenge behavior, not mirror code) and reversible build slices with clear off-switches/rollbacks.
5. **Read-Only Discipline:** Strictly read-only on `<WORK>`; all writes stay in `<LANE>`.
