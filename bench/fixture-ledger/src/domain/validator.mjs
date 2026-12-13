import { isSupportedCurrency } from './currency.mjs';
import { REGION_RATES } from './tax.mjs';

export function validateCustomerPayload(body) {
  const errors = [];
  if (!body || typeof body !== 'object') return ['Payload must be an object'];
  if (!String(body.name || '').trim()) errors.push('name is required');
  const reg = String(body.region || 'US').toUpperCase();
  if (!Object.prototype.hasOwnProperty.call(REGION_RATES, reg)) errors.push(`unsupported region: ${reg}`);
  if (body.email && !String(body.email).includes('@')) errors.push('invalid email');
  return errors;
}

export function validateInvoicePayload(body) {
  const errors = [];
  if (!body || typeof body !== 'object') return ['Payload must be an object'];
  if (!String(body.customer_id || '').trim()) errors.push('customer_id is required');
  if (!Array.isArray(body.lines) || body.lines.length === 0) errors.push('lines must be a non-empty array');
  const cur = String(body.currency || 'USD').toUpperCase();
  if (!isSupportedCurrency(cur)) errors.push(`unsupported currency: ${cur}`);
  return errors;
}

export function validatePaymentPayload(body) {
  const errors = [];
  if (!body || typeof body !== 'object') return ['Payload must be an object'];
  if (!String(body.invoice_id || '').trim()) errors.push('invoice_id is required');
  if (!Number.isInteger(body.amount_cents) || body.amount_cents <= 0) errors.push('amount_cents must be positive integer');
  return errors;
}
