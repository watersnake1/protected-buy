/**
 * Price and strike math for a router's market, in either token order. Mirrors contracts/src/libraries/BucketLib.sol
 * (the tests share expected values with BucketLib.t.sol).
 *
 * The asset is the token bought and protected, the quote the token paid and the put settles in. Pool ticks price
 * token1 in token0: when the asset is token1 (WETH in USDC/WETH) a LOWER asset price is a HIGHER tick; when it is
 * token0 (WBTC in WBTC/USDC) a lower price is a lower tick.
 */

const LOG_BASE = Math.log(1.0001)

/** What the math needs to know about a market: token order and decimals. */
export type PriceCtx = { assetIsToken0: boolean; assetDecimals: number; quoteDecimals: number }

/** The mainnet USDC/WETH market (asset WETH, token1). */
export const USDC_WETH: PriceCtx = { assetIsToken0: false, assetDecimals: 18, quoteDecimals: 6 }

/** Asset price, in quote units, at a pool tick. */
export function tickToPrice(tick: number, ctx: PriceCtx): number {
  const scale = 10 ** (ctx.assetDecimals - ctx.quoteDecimals)
  const p = Math.pow(1.0001, tick) // token1 per token0, raw units
  return ctx.assetIsToken0 ? p * scale : scale / p
}

/** Pool tick (floored) for a Q96 sqrt price. */
export function sqrtPriceX96ToTick(sqrtPriceX96: bigint): number {
  const ratio = Number(sqrtPriceX96) / 2 ** 96
  return Math.floor(Math.log(ratio * ratio) / LOG_BASE)
}

/** Tick offset that moves the asset price to `bps / 10_000` of its value (BucketLib.tickOffsetForBps). */
export function tickOffsetForBps(bps: number, assetIsToken0: boolean): number {
  const t = Math.floor(Math.log(bps / 10_000) / LOG_BASE + 1e-9) // <= 0
  return (assetIsToken0 ? t : -t) || 0
}

/** Snap to the nearest multiple of `grid`, ties up (BucketLib.snap). */
export function snap(tick: number, grid: number): number {
  let q = Math.trunc(tick / grid)
  let r = tick % grid
  if (r < 0) {
    q -= 1
    r += grid
  }
  if (r * 2 >= grid) q += 1
  return q * grid
}

export function halfRange(width: number, tickSpacing: number): number {
  return Math.trunc((width * tickSpacing) / 2)
}

/** The strike tick the router picks for `floorBps` with the pool at `tick`. */
export function strikeFor(tick: number, floorBps: number, grid: number, assetIsToken0: boolean): number {
  return snap(tick + tickOffsetForBps(floorBps, assetIsToken0), grid)
}

/** True when the whole put chunk lies below the current asset price (BucketLib.isOutOfTheMoney). */
export function isOutOfTheMoney(strike: number, half: number, tick: number, assetIsToken0: boolean): boolean {
  return assetIsToken0 ? tick > strike + half : tick < strike - half
}

/** The put's range as asset prices: it starts paying below `high` and pays in full below `low`. */
export function rangePrices(strike: number, half: number, ctx: PriceCtx) {
  const a = tickToPrice(strike - half, ctx)
  const b = tickToPrice(strike + half, ctx)
  return { low: Math.min(a, b), high: Math.max(a, b), strike: tickToPrice(strike, ctx) }
}

/** Asset amount (whole units) represented by Uniswap liquidity `L` over [tickLower, tickUpper]. */
export function liquidityToAsset(liquidity: bigint, tickLower: number, tickUpper: number, ctx: PriceCtx): number {
  const sqrtL = Math.pow(1.0001, tickLower / 2)
  const sqrtU = Math.pow(1.0001, tickUpper / 2)
  const raw = ctx.assetIsToken0 ? Number(liquidity) * (1 / sqrtL - 1 / sqrtU) : Number(liquidity) * (sqrtU - sqrtL)
  return raw / 10 ** ctx.assetDecimals
}

/**
 * Value (in quote units) of a long Panoptic put of `notional` asset over the price range [priceLow, priceHigh], with
 * the asset at `price`.
 *
 * The put borrows Uniswap liquidity that was all quote when minted (the range sits below the price) and owes it back
 * as it is now. Above the range it is worth nothing; below it pays like a vanilla put struck at the range's geometric
 * mean (the strike tick); inside the range it follows the liquidity curve, a little above the vanilla payoff.
 */
export function rangePutValue(notional: number, priceLow: number, priceHigh: number, price: number): number {
  const strike = Math.sqrt(priceLow * priceHigh)
  if (price >= priceHigh) return 0
  if (price <= priceLow) return notional * (strike - price)
  const L = notional / (1 / Math.sqrt(priceLow) - 1 / Math.sqrt(priceHigh))
  const quote = L * (Math.sqrt(price) - Math.sqrt(priceLow))
  const asset = L * (1 / Math.sqrt(price) - 1 / Math.sqrt(priceHigh))
  return notional * strike - (quote + asset * price)
}

/** Split a Panoptic LeftRight uint256 into [right, left]. */
export function leftRight(x: bigint): [bigint, bigint] {
  const mask = (1n << 128n) - 1n
  return [x & mask, x >> 128n]
}

// ---------------------------------------------------------------- amounts and formatting

/** A token amount in base units as a number of whole tokens. */
export function toUnits(x: bigint, decimals: number): number {
  return Number(x) / 10 ** decimals
}

export function fmtUsd(v: number, maximumFractionDigits = 2): string {
  if (!Number.isFinite(v)) return '–'
  return v.toLocaleString(undefined, { style: 'currency', currency: 'USD', maximumFractionDigits })
}

export function fmtNum(v: number, digits = 4): string {
  if (!Number.isFinite(v)) return '–'
  return v.toLocaleString(undefined, { maximumFractionDigits: digits })
}

export function fmtPct(v: number, digits = 1): string {
  if (!Number.isFinite(v)) return '–'
  return `${(v * 100).toFixed(digits)}%`
}
