import test from 'node:test';
import assert from 'node:assert/strict';
import { inDateRange, parseIsoDate } from '../../src/utils/date.mjs';

test('parseIsoDate accepts YYYY-MM-DD', () => {
  assert.equal(parseIsoDate('2026-12-05'), '2026-12-05');
});

test('parseIsoDate rejects malformed dates', () => {
  assert.throws(() => parseIsoDate('12/05/2026'), /Invalid ISO date/);
});

test('inDateRange checks inclusive bounds', () => {
  assert.equal(inDateRange('2026-12-05', '2026-12-01', '2026-12-05'), true);
  assert.equal(inDateRange('2026-11-30', '2026-12-01', '2026-12-05'), false);
});

test('inDateRange works with open upper bound', () => {
  assert.equal(inDateRange('2026-12-10', '2026-12-01', ''), true);
});
