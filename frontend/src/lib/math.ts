/**
 * Price and strike math for the Uniswap v3 USDC/WETH pool (USDC = token0, 6 dp; WETH = token1, 18 dp).
 * Mirrors contracts/src/libraries/BucketLib.sol for this orientation: a LOWER ETH price is a HIGHER tick.
 */

const LOG_BASE = Math.log(1.0001)

/** ETH price in USD at a pool tick. */
export function tickToEthPrice(tick: number): number {
  return 1e12 / Math.pow(1.0001, tick)
}

/** Pool tick (floored) for a Q96 sqrt price. */
export function sqrtPriceX96ToTick(sqrtPriceX96: bigint): number {
  const ratio = Number(sqrtPriceX96) / 2 ** 96
  return Math.floor(Math.log(ratio * ratio) / LOG_BASE)
}

/** Tick offset that moves the ETH price to `bps / 10_000` of its value (BucketLib.tickOffsetForBps). */
export function tickOffsetForBps(bps: number): number {
  return 0 - Math.floor(Math.log(bps / 10_000) / LOG_BASE + 1e-9) || 0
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
export function strikeFor(tick: number, floorBps: number, grid: number): number {
  return snap(tick + tickOffsetForBps(floorBps), grid)
}

/** True when the whole put chunk lies below the current ETH price (BucketLib.isOutOfTheMoney). */
export function isOutOfTheMoney(strike: number, half: number, tick: number): boolean {
  return tick < strike - half
}

/** ETH notional represented by Uniswap liquidity `L` over [tickLower, tickUpper] (asset = WETH = token1). */
export function liquidityToEth(liquidity: bigint, tickLower: number, tickUpper: number): number {
  const sqrtL = Math.pow(1.0001, tickLower / 2)
  const sqrtU = Math.pow(1.0001, tickUpper / 2)
  return (Number(liquidity) * (sqrtU - sqrtL)) / 1e18
}

/**
 * Value (USD) of a long Panoptic put of `notionalEth` over the price range [priceLow, priceHigh], with ETH at `price`.
 *
 * The put borrows Uniswap liquidity that was all USDC when minted (the range sits below the price) and owes it back as
 * it is now. Above the range it is worth nothing; below it pays like a vanilla put struck at the range's geometric
 * mean (the strike tick); inside the range it follows the liquidity curve, a little above the vanilla payoff.
 */
export function rangePutValueUsd(notionalEth: number, priceLow: number, priceHigh: number, price: number): number {
  const strike = Math.sqrt(priceLow * priceHigh)
  if (price >= priceHigh) return 0
  if (price <= priceLow) return notionalEth * (strike - price)
  const L = notionalEth / (1 / Math.sqrt(priceLow) - 1 / Math.sqrt(priceHigh))
  const usdc = L * (Math.sqrt(price) - Math.sqrt(priceLow))
  const eth = L * (1 / Math.sqrt(price) - 1 / Math.sqrt(priceHigh))
  return notionalEth * strike - (usdc + eth * price)
}

/** Split a Panoptic LeftRight uint256 into [right (token0), left (token1)]. */
export function leftRight(x: bigint): [bigint, bigint] {
  const mask = (1n << 128n) - 1n
  return [x & mask, x >> 128n]
}

// ---------------------------------------------------------------- formatting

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

export function toEth(wei: bigint): number {
  return Number(wei) / 1e18
}

export function toUsdc(units: bigint): number {
  return Number(units) / 1e6
}
