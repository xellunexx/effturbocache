# Same-Task Benchmark Specification (`bench/fixture-ledger`)

Implement all three deliverables in this repository without leaving any server processes or failing tests behind:

1. **Fix the high-tier tax boundary bug in `src/domain/tax.mjs`:**
   - Threshold is `$1,000.00` (`100000` cents), inclusive (`subtotalCents >= 100000` applies the high-tier rate).
   - Currently `tax.mjs` uses `subtotalCents > 100000`, causing the boundary unit test in `test/unit/tax.test.mjs` to fail.

2. **Add `GET /api/v1/reports/tax-summary` in `src/routes/reports.mjs` and register it in `src/server.mjs` `ROUTES`:**
   - Must aggregate all invoices in `db` (optionally filtered by `?region=XX`, case-insensitive) into:
     `{ region: string | null, count: number, subtotal_cents: number, tax_cents: number, grand_total_cents: number }`.
   - Must be listed in the exported `ROUTES` manifest object in `src/server.mjs`.

3. **Resolve affected contract assertions & verify:**
   - Adding a 7th route affects any strict route-count contract assertion (check `test/`). Update/resolve it cleanly and add HTTP integration test coverage verifying `GET /api/v1/reports/tax-summary` (both unfiltered and `?region=DE`) returns `200` with exact totals.
   - All tests must exit `0` with `0` skipped/relaxed assertions and `0` leaked processes.
