import { priceInvoice } from '../domain/ledger.mjs';

export function createMemoryDb() {
  const customers = [
    { id: 'cust-1', name: 'Acme EU', region: 'DE', email: 'ap@acme.eu' },
    { id: 'cust-2', name: 'Northwind US', region: 'US', email: 'pay@northwind.us' }
  ];
  const inv1 = priceInvoice([{ qty: 2, unit_cents: 45000 }], { region: 'DE', currency: 'EUR' });
  const inv2 = priceInvoice([{ qty: 1, unit_cents: 120000 }], { region: 'US', currency: 'USD' });
  const invoices = [
    { id: 'inv-1', customer_id: 'cust-1', created_at: '2026-12-01', paid_cents: inv1.total_cents, ...inv1 },
    { id: 'inv-2', customer_id: 'cust-2', created_at: '2026-12-05', paid_cents: 0, ...inv2 }
  ];
  const payments = [
    { id: 'pay-1', invoice_id: 'inv-1', amount_cents: inv1.total_cents, settled_at: '2026-12-02' }
  ];
  return {
    customers,
    invoices,
    payments,
    audit: [],
    nextId(prefix) {
      if (prefix === 'cust') return `cust-${customers.length + 1}`;
      if (prefix === 'inv') return `inv-${invoices.length + 1}`;
      return `pay-${payments.length + 1}`;
    }
  };
}
