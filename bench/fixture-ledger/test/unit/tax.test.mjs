import test from 'node:test';
import assert from 'node:assert/strict';
import { calculateTax, getTaxRate } from '../../src/domain/tax.mjs';

test('standard tier tax below $1000.00 threshold in US', () => {
  assert.equal(getTaxRate(50000, 'US'), 0.07);
  assert.equal(calculateTax(50000, 'US'), 3500);
});

test('high tier tax applies inclusively at exact $1000.00 (100000 cents)', () => {
  assert.equal(getTaxRate(100000, 'US'), 0.09);
  assert.equal(calculateTax(100000, 'US'), 9000);
});

test('tax exempt orders always return zero tax', () => {
  assert.equal(calculateTax(150000, 'DE', { exempt: true }), 0);
});

test('negative subtotal throws RangeError', () => {
  assert.throws(() => getTaxRate(-1, 'US'), RangeError);
});

test('unsupported region throws clear error', () => {
  assert.throws(() => calculateTax(10000, 'ZZ'), /Unsupported tax region/);
});
