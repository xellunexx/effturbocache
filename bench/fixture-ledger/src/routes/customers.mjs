import { validateCustomerPayload } from '../domain/validator.mjs';
import { appendAudit } from '../store/audit-log.mjs';

export function listCustomers(db) {
  return { customers: [...db.customers], count: db.customers.length };
}

export function createCustomer(db, body) {
  const errors = validateCustomerPayload(body);
  if (errors.length) return { status: 400, body: { errors } };
  const customer = {
    id: db.nextId('cust'),
    name: String(body.name).trim(),
    region: String(body.region || 'US').toUpperCase(),
    email: String(body.email || '')
  };
  db.customers.push(customer);
  appendAudit(db, 'customer.created', customer.id, { region: customer.region });
  return { status: 201, body: customer };
}
