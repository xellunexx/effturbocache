import test from 'node:test';
import assert from 'node:assert/strict';
import { validateCustomerPayload, validateInvoicePayload, validatePaymentPayload } from '../../src/domain/validator.mjs';

test('valid customer returns zero errors', () => {
  assert.deepEqual(validateCustomerPayload({ name: 'Beta Co', region: 'DE', email: 'a@b.de' }), []);
});

test('customer catches missing name and bad email', () => {
  const errs = validateCustomerPayload({ name: '', region: 'DE', email: 'invalid' });
  assert.equal(errs.length, 2);
});

test('invoice validator requires lines and customer_id', () => {
  const errs = validateInvoicePayload({ customer_id: '', lines: [], currency: 'JPY' });
  assert.equal(errs.length, 3);
});

test('payment validator rejects non-positive integer cents', () => {
  assert.equal(validatePaymentPayload({ invoice_id: 'inv-1', amount_cents: 0 }).length, 1);
  assert.deepEqual(validatePaymentPayload({ invoice_id: 'inv-1', amount_cents: 100 }), []);
});
