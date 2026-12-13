import http from 'node:http';
import { createMemoryDb } from './store/memory-db.mjs';
import { listCustomers, createCustomer } from './routes/customers.mjs';
import { listInvoices, createInvoice } from './routes/invoices.mjs';
import { listPayments, createPayment } from './routes/payments.mjs';
import { getRevenueReport } from './routes/reports.mjs';

export const ROUTES = {
  'GET /api/v1/customers': 'listCustomers',
  'POST /api/v1/customers': 'createCustomer',
  'GET /api/v1/invoices': 'listInvoices',
  'POST /api/v1/invoices': 'createInvoice',
  'GET /api/v1/payments': 'listPayments',
  'GET /api/v1/reports/revenue': 'getRevenueReport'
};

function sendJson(res, status, data) {
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8' });
  res.end(JSON.stringify(data));
}

function readJson(req) {
  return new Promise((resolve, reject) => {
    let raw = '';
    req.setEncoding('utf8');
    req.on('data', (c) => { raw += c; });
    req.on('end', () => {
      try {
        resolve(raw.trim() ? JSON.parse(raw) : {});
      } catch (e) {
        reject(e);
      }
    });
    req.on('error', reject);
  });
}

export function createLedgerServer(db = createMemoryDb()) {
  const server = http.createServer(async (req, res) => {
    const u = new URL(req.url || '/', 'http://127.0.0.1');
    const q = Object.fromEntries(u.searchParams.entries());
    try {
      if (req.method === 'GET' && u.pathname === '/api/v1/customers') {
        return sendJson(res, 200, listCustomers(db));
      }
      if (req.method === 'POST' && u.pathname === '/api/v1/customers') {
        const r = createCustomer(db, await readJson(req));
        return sendJson(res, r.status, r.body);
      }
      if (req.method === 'GET' && u.pathname === '/api/v1/invoices') {
        return sendJson(res, 200, listInvoices(db, q));
      }
      if (req.method === 'POST' && u.pathname === '/api/v1/invoices') {
        const r = createInvoice(db, await readJson(req));
        return sendJson(res, r.status, r.body);
      }
      if (req.method === 'GET' && u.pathname === '/api/v1/payments') {
        return sendJson(res, 200, listPayments(db));
      }
      if (req.method === 'POST' && u.pathname === '/api/v1/payments') {
        const r = createPayment(db, await readJson(req));
        return sendJson(res, r.status, r.body);
      }
      if (req.method === 'GET' && u.pathname === '/api/v1/reports/revenue') {
        return sendJson(res, 200, getRevenueReport(db, q));
      }
      return sendJson(res, 404, { error: 'Not found' });
    } catch (err) {
      return sendJson(res, 400, { error: err.message });
    }
  });
  return { server, db };
}
