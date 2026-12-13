import { sumCents } from '../domain/currency.mjs';

export function getRevenueReport(db, query = {}) {
  const reg = query.region ? String(query.region).toUpperCase() : null;
  const items = reg ? db.invoices.filter((i) => i.region === reg) : db.invoices;
  const billedCents = sumCents(items.map((i) => i.total_cents));
  const paidCents = sumCents(items.map((i) => i.paid_cents));
  return {
    region: reg,
    count: items.length,
    billed_cents: billedCents,
    paid_cents: paidCents,
    outstanding_cents: billedCents - paidCents
  };
}
