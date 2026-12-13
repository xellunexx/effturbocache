import test from 'node:test';
import assert from 'node:assert/strict';
import { computeDiscountCents } from '../../src/domain/discounts.mjs';

test('coupon discount calculates basis points accurately', () => {
  assert.equal(computeDiscountCents(10000, { coupon: 'WELCOME10' }), 1000);
});

test('volume tier adds 5% above 200000 cents', () => {
  assert.equal(computeDiscountCents(200000, { coupon: 'PARTNER15', volumeTier: true }), 40000);
});

test('invalid coupon throws explicit error', () => {
  assert.throws(() => computeDiscountCents(10000, { coupon: 'NOPE' }), /Invalid coupon/);
});

test('negative subtotal rejected', () => {
  assert.throws(() => computeDiscountCents(-10), RangeError);
});
