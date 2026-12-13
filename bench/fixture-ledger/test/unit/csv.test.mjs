import test from 'node:test';
import assert from 'node:assert/strict';
import { sanitizeCsvCell, toCsv } from '../../src/utils/csv.mjs';

test('formula prefixes are neutralized with leading apostrophe', () => {
  assert.equal(sanitizeCsvCell('=CMD()'), "'=CMD()");
  assert.equal(sanitizeCsvCell('+1+1'), "'+1+1");
  assert.equal(sanitizeCsvCell('@SUM(A1)'), "'@SUM(A1)");
});

test('commas and quotes are properly CSV-escaped', () => {
  assert.equal(sanitizeCsvCell('a,"b"'), '"a,""b"""');
});

test('toCsv prepends UTF-8 BOM', () => {
  const out = toCsv(['id', 'note'], [{ id: '1', note: 'ok' }]);
  assert.ok(out.startsWith('\ufeffid,note\n1,ok\n'));
});

test('nullish cell formats safely as empty string', () => {
  assert.equal(sanitizeCsvCell(null), '');
});
