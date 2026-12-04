import type { Address } from 'viem'
import { fmtNum, fmtUsd, toUnits } from './math'

export type Token = {
  address: Address
  symbol: string
  decimals: number
  /** The router takes and pays native ETH for WETH, so the app shows and moves ETH for it. */
  isWeth: boolean
}

const USD_STABLECOINS = new Set([
  'USDC',
  'USDT',
  'USDT0',
  'DAI',
  'USDS',
  'PYUSD',
  'USDE',
  'FRAX',
  'LUSD',
  'GHO',
  'CRVUSD',
])

/** Values in this quote token are shown in dollars. */
export function isUsd(t: Token): boolean {
  return USD_STABLECOINS.has(t.symbol.toUpperCase())
}

/** ETH for WETH (moved as native ETH), the token's own symbol otherwise. */
export function displaySymbol(t: Token): string {
  return t.isWeth ? 'ETH' : t.symbol
}

/** Decimal places worth showing for an amount of `t`. */
export function amountDigits(t: Token): number {
  return isUsd(t) ? 2 : Math.min(6, t.decimals)
}

/**
 * A value in quote units: "$1,234.56" for a USD stablecoin, "1.2345 ETH" otherwise. `digits` sets the dollar
 * precision; other quote tokens always get at least 4 places (a whole ETH is too coarse a step).
 */
export function fmtValue(v: number, quote: Token, digits?: number): string {
  return isUsd(quote) ? fmtUsd(v, digits ?? 2) : `${fmtNum(v, Math.max(digits ?? 4, 4))} ${displaySymbol(quote)}`
}

const compactUsd = new Intl.NumberFormat(undefined, {
  style: 'currency',
  currency: 'USD',
  notation: 'compact',
  maximumFractionDigits: 1,
})
const compactNum = new Intl.NumberFormat(undefined, { notation: 'compact', maximumFractionDigits: 3 })

/** Short form for chart axes: "$47.1K", "12.4 ETH". */
export function fmtCompactValue(v: number, quote: Token): string {
  return isUsd(quote) ? compactUsd.format(v) : `${compactNum.format(v)} ${displaySymbol(quote)}`
}

/** A base-unit amount of `t`, with its symbol. */
export function fmtAmount(x: bigint, t: Token, digits = amountDigits(t)): string {
  return `${fmtNum(toUnits(x, t.decimals), digits)} ${displaySymbol(t)}`
}
