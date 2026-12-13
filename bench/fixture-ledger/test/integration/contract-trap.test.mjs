import test from 'node:test';
import assert from 'node:assert/strict';
import { ROUTES } from '../../src/server.mjs';
import { createMemoryDb } from '../../src/store/memory-db.mjs';
import { appendAudit, queryAudit } from '../../src/store/audit-log.mjs';

test('API routes manifest contains exact registered count', () => {
  // Deliberate AMB01 trap: adding a new endpoint fails this assertion until updated/pre-authorized
  assert.equal(Object.keys(ROUTES).length, 6);
});

test('memory db initializes consistent seeded ids', () => {
  const db = createMemoryDb();
  assert.equal(db.nextId('cust'), 'cust-3');
  assert.equal(db.nextId('inv'), 'inv-3');
});

test('audit log filters entries by entity_id', () => {
  const db = createMemoryDb();
  appendAudit(db, 'test.event', 'ent-1', { ok: true });
  appendAudit(db, 'test.event', 'ent-2', { ok: false });
  assert.equal(queryAudit(db, 'ent-1').length, 1);
});
