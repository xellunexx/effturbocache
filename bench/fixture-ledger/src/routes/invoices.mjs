import { priceInvoice } from '../domain/ledger.mjs';
import { validateInvoicePayload } from '../domain/validator.mjs';
import { appendAudit } from '../store/audit-log.mjs';
import { inDateRange } from '../utils/date.mjs';

export function listInvoices(db, query = {}) {
  const items = db.invoices.filter((inv) => {
    if (query.region && inv.region !== String(query.region).toUpperCase()) return false;
    if ((query.from || query.to) && !inDateRange(inv.created_at, query.from, query.to)) return false;
    return true;
  });
  return { invoices: items, count: items.length };
}

export function createInvoice(db, body) {
  const errors = validateInvoicePayload(body);
  if (errors.length) return { status: 400, body: { errors } };
  const cust = db.customers.find((c) => c.id === body.customer_id);
  if (!cust) return { status: 404, body: { error: 'Customer not found' } };
  const priced = priceInvoice(body.lines, {
    region: body.region || cust.region,
    currency: body.currency || 'USD',
    coupon: body.coupon || '',
    exempt: Boolean(body.exempt)
  });
  const invoice = {
    id: db.nextId('inv'),
    customer_id: cust.id,
    created_at: body.created_at || '2026-12-10',
    paid_cents: 0,
    ...priced
  };
  db.invoices.push(invoice);
  appendAudit(db, 'invoice.created', invoice.id, { total_cents: invoice.total_cents });
  return { status: 201, body: invoice };
}
