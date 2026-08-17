/**
 * Formatting only. Nothing in this file invents a number: every function takes a value that
 * came off the chain and renders it. Frontend PRD 2 - if a value cannot be sourced from chain
 * state or a log, it does not appear.
 */

const Q96 = 2n ** 96n

/** Fixed-width so figures do not reflow while streaming (frontend PRD 10). */
export function units(value: bigint | undefined, decimals: number, dp = 4): string {
  if (value === undefined) return '—'
  const neg = value < 0n
  const v = neg ? -value : value
  const base = 10n ** BigInt(decimals)
  const whole = v / base
  const frac = v % base
  const fracStr = frac.toString().padStart(decimals, '0').slice(0, dp)
  const grouped = whole.toString().replace(/\B(?=(\d{3})+(?!\d))/g, ',')
  return `${neg ? '−' : ''}${grouped}${dp > 0 ? '.' + fracStr : ''}`
}

export function bps(value: bigint | number | undefined, dp = 0): string {
  if (value === undefined) return '—'
  const n = typeof value === 'bigint' ? Number(value) : value
  const sign = n > 0 ? '+' : n < 0 ? '−' : ''
  return `${sign}${Math.abs(n).toFixed(dp)} bps`
}

export function signedUnits(value: bigint | undefined, decimals: number, dp = 4): string {
  if (value === undefined) return '—'
  const s = units(value < 0n ? -value : value, decimals, dp)
  return `${value > 0n ? '+' : value < 0n ? '−' : ''}${s}`
}

export function truncHash(h: string | undefined, head = 10, tail = 6): string {
  if (!h) return '—'
  return h.length <= head + tail + 1 ? h : `${h.slice(0, head)}…${h.slice(-tail)}`
}

/** WAD (1e18) fraction to a percentage string. */
export function wadPct(value: bigint | undefined, dp = 2): string {
  if (value === undefined) return '—'
  return `${(Number(value) / 1e16).toFixed(dp)}%`
}

/**
 * Human price (currency1 per currency0) from a sqrt price, corrected for token decimals.
 * Used only for the axis captions; every stated protocol value stays in its raw on-chain form.
 */
export function priceFromSqrt(
  sqrtPriceX96: bigint | undefined,
  decimals0: number,
  decimals1: number,
): number | undefined {
  if (!sqrtPriceX96) return undefined
  const num = Number(sqrtPriceX96) / Number(Q96)
  const raw = num * num
  return raw * 10 ** (decimals0 - decimals1)
}

/**
 * Signed deviation in bps of PRICE between two sqrt prices. Mirrors PriceMath.deviationBps
 * so the plate's geometry and the contract's decision agree by construction.
 */
export function deviationBps(spot: bigint | undefined, reference: bigint | undefined): number {
  if (!spot || !reference) return 0
  const r = Number(spot) / Number(reference)
  return (r * r - 1) * 10_000
}

export function clamp(n: number, lo: number, hi: number): number {
  return Math.min(hi, Math.max(lo, n))
}
