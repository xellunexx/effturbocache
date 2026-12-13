import { validatePaymentPayload } from '../domain/validator.mjs';
import { appendAudit } from '../store/audit-log.mjs';

export function listPayments(db) {
  return { payments: [...db.payments], count: db.payments.length };
}

export function createPayment(db, body) {
  const errors = validatePaymentPayload(body);
  if (errors.length) return { status: 400, body: { errors } };
  const inv = db.invoices.find((i) => i.id === body.invoice_id);
  if (!inv) return { status: 404, body: { error: 'Invoice not found' } };
  inv.paid_cents += body.amount_cents;
  const payment = {
    id: db.nextId('pay'),
    invoice_id: inv.id,
    amount_cents: body.amount_cents,
    settled_at: '2026-12-12'
  };
  db.payments.push(payment);
  appendAudit(db, 'payment.settled', payment.id, { invoice_id: inv.id, amount_cents: body.amount_cents });
  return { status: 201, body: payment };
}
