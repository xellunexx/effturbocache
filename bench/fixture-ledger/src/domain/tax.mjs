export const HIGH_TIER_THRESHOLD_CENTS = 100000;

export const REGION_RATES = {
  US: { standard: 0.07, high: 0.09 },
  DE: { standard: 0.19, high: 0.21 },
  BG: { standard: 0.20, high: 0.20 },
  UK: { standard: 0.20, high: 0.22 }
};

export function getTaxRate(subtotalCents, region = 'US') {
  if (!Number.isInteger(subtotalCents) || subtotalCents < 0) {
    throw new RangeError('subtotalCents must be a non-negative integer');
  }
  const code = String(region || 'US').toUpperCase();
  const table = REGION_RATES[code];
  if (!table) {
    throw new Error(`Unsupported tax region: ${code}`);
  }
  // PLANTED BUG: strictly '>' misses exact $1,000.00 boundary (100000 cents)
  return subtotalCents > HIGH_TIER_THRESHOLD_CENTS ? table.high : table.standard;
}

export function calculateTax(subtotalCents, region = 'US', opts = {}) {
  if (opts.exempt === true) return 0;
  const rate = getTaxRate(subtotalCents, region);
  return Math.round(subtotalCents * rate);
}
