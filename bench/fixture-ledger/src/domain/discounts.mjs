export const COUPON_BPS = {
  WELCOME10: 1000,
  PARTNER15: 1500,
  VIP20: 2000
};

export function computeDiscountCents(subtotalCents, { coupon = '', volumeTier = false } = {}) {
  if (!Number.isInteger(subtotalCents) || subtotalCents < 0) {
    throw new RangeError('subtotalCents must be non-negative integer');
  }
  let bps = 0;
  const code = String(coupon || '').trim().toUpperCase();
  if (code) {
    if (!Object.prototype.hasOwnProperty.call(COUPON_BPS, code)) {
      throw new Error(`Invalid coupon code: ${code}`);
    }
    bps += COUPON_BPS[code];
  }
  if (volumeTier && subtotalCents >= 200000) {
    bps += 500;
  }
  const cappedBps = Math.min(bps, 3500);
  return Math.round((subtotalCents * cappedBps) / 10000);
}
