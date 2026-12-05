/** Format a base-unit integer with an exact fractional part. No floating point. */
export function formatUnitsExact(amount: bigint, decimals: number): string {
  if (!Number.isInteger(decimals) || decimals < 0 || decimals > 36) {
    throw new Error(`Unsupported decimals: ${decimals}`);
  }
  const negative = amount < 0n;
  const value = negative ? -amount : amount;
  const base = 10n ** BigInt(decimals);
  const whole = value / base;
  if (decimals === 0) return negative ? `-${whole}` : whole.toString();
  const fraction = (value % base).toString().padStart(decimals, "0");
  return `${negative ? "-" : ""}${whole}.${fraction}`;
}
