const RATES_TO_EUR = {
  EUR: 1.0,
  USD: 0.92,
  GBP: 1.17,
  BGN: 0.51129
};

export function isSupportedCurrency(code) {
  return Object.prototype.hasOwnProperty.call(RATES_TO_EUR, String(code || '').toUpperCase());
}

export function convertCents(amountCents, fromCurrency, toCurrency = 'EUR') {
  if (!Number.isInteger(amountCents)) {
    throw new TypeError('amountCents must be an integer');
  }
  const src = String(fromCurrency || '').toUpperCase();
  const dst = String(toCurrency || '').toUpperCase();
  if (!isSupportedCurrency(src) || !isSupportedCurrency(dst)) {
    throw new Error(`Unsupported currency pair: ${src}->${dst}`);
  }
  if (src === dst) return amountCents;
  const eurValue = amountCents * RATES_TO_EUR[src];
  return Math.round(eurValue / RATES_TO_EUR[dst]);
}

export function sumCents(values) {
  let total = 0;
  for (const v of values) {
    if (!Number.isInteger(v)) throw new TypeError('All amounts must be integer cents');
    total += v;
  }
  return total;
}
