import { describe, expect, it } from 'vitest'
import {
  halfRange,
  isOutOfTheMoney,
  leftRight,
  liquidityToAsset,
  rangePrices,
  snap,
  sqrtPriceX96ToTick,
  strikeFor,
  tickOffsetForBps,
  tickToPrice,
  USDC_WETH,
  type PriceCtx,
} from './math'

/** WBTC/USDC: WBTC (8 dp) is token0, USDC (6 dp) token1. */
const WBTC_USDC: PriceCtx = { assetIsToken0: true, assetDecimals: 8, quoteDecimals: 6 }

// Expected values match contracts/test/unit/BucketLib.t.sol.
describe('strike math (mirrors BucketLib)', () => {
  it('computes tick offsets for floors, signed by orientation', () => {
    expect(tickOffsetForBps(9000, false)).toBe(1054)
    expect(tickOffsetForBps(9000, true)).toBe(-1054)
    expect(tickOffsetForBps(7500, false)).toBe(2877)
    expect(tickOffsetForBps(10_000, false)).toBe(0)
    expect(tickOffsetForBps(10_000, true)).toBe(0)
  })

  it('snaps to the grid like Solidity', () => {
    expect(snap(1054, 250)).toBe(1000)
    expect(snap(1125, 250)).toBe(1250)
    expect(snap(1124, 250)).toBe(1000)
    expect(snap(-1054, 250)).toBe(-1000)
    expect(snap(-1126, 250)).toBe(-1250)
  })

  it('picks the router strike and checks moneyness in both orientations', () => {
    expect(strikeFor(202_686, 9000, 250, false)).toBe(203_750)
    // asset token0: the strike sits below the current tick
    expect(strikeFor(62_287, 9000, 240, true)).toBe(61_200)
    expect(halfRange(96, 10)).toBe(480)
    expect(isOutOfTheMoney(2000, 480, 1519, false)).toBe(true)
    expect(isOutOfTheMoney(2000, 480, 1520, false)).toBe(false)
    expect(isOutOfTheMoney(-2000, 480, -1519, true)).toBe(true)
    expect(isOutOfTheMoney(-2000, 480, -1520, true)).toBe(false)
  })
})

describe('prices', () => {
  it('converts ticks to asset prices in quote units', () => {
    // ETH as token1 (USDC/WETH): a higher tick is a lower price
    expect(tickToPrice(202_658, USDC_WETH)).toBeGreaterThan(1575)
    expect(tickToPrice(202_658, USDC_WETH)).toBeLessThan(1595)
    expect(tickToPrice(202_000, USDC_WETH)).toBeGreaterThan(tickToPrice(202_658, USDC_WETH))
    // WBTC as token0: price = 1.0001^tick * 10^(8-6), and a higher tick is a higher price
    expect(tickToPrice(62_287, WBTC_USDC)).toBeCloseTo(Math.pow(1.0001, 62_287) * 100, 6)
    expect(tickToPrice(62_287, WBTC_USDC)).toBeGreaterThan(50_000)
    expect(tickToPrice(62_287, WBTC_USDC)).toBeLessThan(51_000)
  })

  it('orders a put range low to high whatever the orientation', () => {
    for (const [strike, ctx] of [
      [203_750, USDC_WETH],
      [61_200, WBTC_USDC],
    ] as const) {
      const r = rangePrices(strike, 480, ctx)
      expect(r.low).toBeLessThan(r.strike)
      expect(r.strike).toBeLessThan(r.high)
      expect(r.strike).toBeCloseTo(Math.sqrt(r.low * r.high), 6)
    }
  })

  it('converts sqrt prices to ticks', () => {
    // observed on mainnet: sqrtPriceX96 1993959177466186180939556096844742 at tick 202676
    expect(sqrtPriceX96ToTick(1993959177466186180939556096844742n)).toBe(202_676)
  })

  it('splits LeftRight words and converts liquidity to asset amounts', () => {
    const [right, left] = leftRight((5n << 128n) | 7n)
    expect(right).toBe(7n)
    expect(left).toBe(5n)
    const tl = 203_270
    const tu = 204_230
    // 1 ETH as token1 over a range: L = amount1 / (sqrtU - sqrtL)
    const L1 = BigInt(Math.round(1e18 / (Math.pow(1.0001, tu / 2) - Math.pow(1.0001, tl / 2))))
    expect(liquidityToAsset(L1, tl, tu, USDC_WETH)).toBeCloseTo(1, 6)
    // 1 WBTC as token0: L = amount0 / (1/sqrtL - 1/sqrtU)
    const L0 = BigInt(Math.round(1e8 / (1 / Math.pow(1.0001, tl / 2) - 1 / Math.pow(1.0001, tu / 2))))
    expect(liquidityToAsset(L0, tl, tu, WBTC_USDC)).toBeCloseTo(1, 6)
  })
})
