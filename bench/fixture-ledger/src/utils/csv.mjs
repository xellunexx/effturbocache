export function sanitizeCsvCell(val) {
  const s = String(val ?? '');
  const guarded = /^[=+\-@\t\r]/.test(s) ? `'${s}` : s;
  if (/[",\n\r]/.test(guarded)) {
    return `"${guarded.replace(/"/g, '""')}"`;
  }
  return guarded;
}

export function toCsv(headers, rows) {
  const head = headers.map(sanitizeCsvCell).join(',');
  const body = rows.map((row) => headers.map((h) => sanitizeCsvCell(row[h])).join(','));
  return '\ufeff' + [head, ...body].join('\n') + '\n';
}
