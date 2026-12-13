import test from 'node:test';
import assert from 'node:assert/strict';
import { ledgerBalance, priceInvoice } from '../../src/domain/ledger.mjs';

test('priceInvoice computes gross, discount, tax, and total', () => {
  const res = priceInvoice([{ qty: 2, unit_cents: 25000 }], { region: 'US', currency: 'USD', coupon: 'WELCOME10' });
  assert.equal(res.gross_cents, 50000);
  assert.equal(res.discount_cents, 5000);
  assert.equal(res.subtotal_cents, 45000);
  assert.equal(res.tax_cents, 3150);
  assert.equal(res.total_cents, 48150);
});

test('priceInvoice rejects empty lines', () => {
  assert.throws(() => priceInvoice([]), /at least one line item/);
});

test('ledgerBalance detects balanced vs unbalanced postings', () => {
  assert.deepEqual(ledgerBalance([{ side: 'debit', cents: 500 }, { side: 'credit', cents: 500 }]), {
    debit: 500,
    credit: 500,
    balanced: true
  });
});

test('ledgerBalance throws on unknown side', () => {
  assert.throws(() => ledgerBalance([{ side: 'other', cents: 100 }]), /Unknown ledger side/);
});
