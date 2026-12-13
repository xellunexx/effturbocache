export function parseIsoDate(raw) {
  const s = String(raw || '').trim();
  if (!/^\d{4}-\d{2}-\d{2}$/.test(s)) {
    throw new Error(`Invalid ISO date: ${s}`);
  }
  const ts = Date.parse(`${s}T00:00:00Z`);
  if (Number.isNaN(ts)) throw new Error(`Invalid calendar date: ${s}`);
  return s;
}

export function inDateRange(dateStr, fromDate, toDate) {
  const d = parseIsoDate(dateStr);
  if (fromDate && d < parseIsoDate(fromDate)) return false;
  if (toDate && d > parseIsoDate(toDate)) return false;
  return true;
}
