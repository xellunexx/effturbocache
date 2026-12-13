import test from 'node:test';
import assert from 'node:assert/strict';
import { formatMoney, redactEmail, slugify } from '../../src/utils/format.mjs';

test('formatMoney handles negative and positive cents', () => {
  assert.equal(formatMoney(1250, 'EUR'), 'EUR 12.50');
  assert.equal(formatMoney(-50, 'USD'), '-USD 0.50');
});

test('slugify normalizes punctuation and case', () => {
  assert.equal(slugify('  Acme & Sons Ltd! '), 'acme-sons-ltd');
});

test('redactEmail hides local-part characters', () => {
  assert.equal(redactEmail('alice@example.com'), 'a***@example.com');
  assert.equal(redactEmail('bad'), '***');
});
