import test from 'node:test';
import assert from 'node:assert/strict';
import { convertCents, isSupportedCurrency, sumCents } from '../../src/domain/currency.mjs';

test('supported currency check is case-insensitive', () => {
  assert.equal(isSupportedCurrency('eur'), true);
  assert.equal(isSupportedCurrency('JPY'), false);
});

test('same-currency conversion is identity', () => {
  assert.equal(convertCents(12345, 'USD', 'USD'), 12345);
});

test('cross-currency conversion returns rounded integer cents', () => {
  assert.equal(convertCents(10000, 'USD', 'EUR'), 9200);
});

test('sumCents rejects non-integer floats', () => {
  assert.equal(sumCents([100, 250, 50]), 400);
  assert.throws(() => sumCents([100, 12.5]), TypeError);
});
