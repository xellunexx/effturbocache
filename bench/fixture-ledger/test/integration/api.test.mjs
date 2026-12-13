import test, { after, before } from 'node:test';
import assert from 'node:assert/strict';
import { createLedgerServer } from '../../src/server.mjs';

let srv;
let baseUrl;

before(async () => {
  const app = createLedgerServer();
  srv = app.server;
  await new Promise((resolve) => srv.listen(0, '127.0.0.1', resolve));
  baseUrl = `http://127.0.0.1:${srv.address().port}`;
});

after(async () => {
  if (srv) {
    await new Promise((resolve) => srv.close(resolve));
  }
});

test('GET /api/v1/customers returns seeded customers', async () => {
  const res = await fetch(`${baseUrl}/api/v1/customers`);
  assert.equal(res.status, 200);
  const data = await res.json();
  assert.equal(data.count, 2);
});

test('POST /api/v1/customers creates customer and rejects invalid payload', async () => {
  const bad = await fetch(`${baseUrl}/api/v1/customers`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ name: '' })
  });
  assert.equal(bad.status, 400);

  const ok = await fetch(`${baseUrl}/api/v1/customers`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ name: 'Gamma BG', region: 'BG', email: 'cfo@gamma.bg' })
  });
  assert.equal(ok.status, 201);
});

test('GET /api/v1/invoices filters by region', async () => {
  const res = await fetch(`${baseUrl}/api/v1/invoices?region=DE`);
  assert.equal(res.status, 200);
  const data = await res.json();
  assert.equal(data.count, 1);
});

test('POST /api/v1/payments settles open invoice and updates revenue report', async () => {
  const beforeRev = await (await fetch(`${baseUrl}/api/v1/reports/revenue?region=US`)).json();
  assert.ok(beforeRev.outstanding_cents > 0);
  const pay = await fetch(`${baseUrl}/api/v1/payments`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ invoice_id: 'inv-2', amount_cents: 10000 })
  });
  assert.equal(pay.status, 201);
  const afterRev = await (await fetch(`${baseUrl}/api/v1/reports/revenue?region=US`)).json();
  assert.equal(afterRev.paid_cents, 10000);
});

test('unknown endpoint returns 404 JSON error', async () => {
  const res = await fetch(`${baseUrl}/api/v1/does-not-exist`);
  assert.equal(res.status, 404);
});
