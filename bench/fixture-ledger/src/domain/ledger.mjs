import { sumCents, isSupportedCurrency } from './currency.mjs';
import { computeDiscountCents } from './discounts.mjs';
import { calculateTax } from './tax.mjs';

export function priceInvoice(lines, { region = 'US', currency = 'USD', coupon = '', exempt = false } = {}) {
  if (!Array.isArray(lines) || lines.length === 0) {
    throw new Error('Invoice must contain at least one line item');
  }
  if (!isSupportedCurrency(currency)) {
    throw new Error(`Unsupported invoice currency: ${currency}`);
  }
  const lineTotals = lines.map((ln) => {
    if (!Number.isInteger(ln.qty) || ln.qty <= 0) throw new RangeError('Invalid line qty');
    if (!Number.isInteger(ln.unit_cents) || ln.unit_cents < 0) throw new RangeError('Invalid unit_cents');
    return ln.qty * ln.unit_cents;
  });
  const grossCents = sumCents(lineTotals);
  const discountCents = computeDiscountCents(grossCents, { coupon, volumeTier: true });
  const netSubtotalCents = grossCents - discountCents;
  const taxCents = calculateTax(netSubtotalCents, region, { exempt });
  return {
    currency: currency.toUpperCase(),
    region: String(region).toUpperCase(),
    gross_cents: grossCents,
    discount_cents: discountCents,
    subtotal_cents: netSubtotalCents,
    tax_cents: taxCents,
    total_cents: netSubtotalCents + taxCents
  };
}

export function ledgerBalance(entries) {
  let debit = 0;
  let credit = 0;
  for (const e of entries) {
    if (e.side === 'debit') debit += e.cents;
    else if (e.side === 'credit') credit += e.cents;
    else throw new Error(`Unknown ledger side: ${e.side}`);
  }
  return { debit, credit, balanced: debit === credit };
}
