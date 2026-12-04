import { describe, expect, it } from 'vitest'
import { rangePutValueUsd } from './math'
import { entryPrice, protectedPnl, unprotectedPnl, worstCasePnl, type PnlInputs } from './pnl'

describe('rangePutValueUsd', () => {
  const low = 1800
  const high = 2000
  const strike = Math.sqrt(low * high)

  it('is worthless above the range and a vanilla put below it', () => {
    expect(rangePutValueUsd(2, low, high, 2100)).toBe(0)
    expect(rangePutValueUsd(2, low, high, 2000)).toBe(0)
    expect(rangePutValueUsd(2, low, high, 1500)).toBeCloseTo(2 * (strike - 1500), 9)
  })

  it('is continuous at the range edges and at least the vanilla payoff inside', () => {
    expect(rangePutValueUsd(1, low, high, high - 1e-9)).toBeCloseTo(0, 4)
    expect(rangePutValueUsd(1, low, high, low + 1e-9)).toBeCloseTo(strike - low, 4)
    for (const p of [1820, 1880, strike, 1950, 1990]) {
      const v = rangePutValueUsd(1, low, high, p)
      expect(v).toBeGreaterThanOrEqual(Math.max(0, strike - p) - 1e-9)
      expect(v).toBeLessThanOrEqual(strike - low)
    }
  })
})

describe('protected buy P&L', () => {
  // 1,000 USDC at $2,000: 25 USDC and some ETH kept as reserve, fully covered by a put struck near $1,800
  const i: PnlInputs = {
    usdcIn: 1000,
    ethBought: 0.4875,
    reserveUsdc: 25,
    notionalEth: 0.4875,
    rangeLow: 1700,
    rangeHigh: 1900,
    feesUsd: 1,
  }

  it('matches the unprotected buy at entry, less fees', () => {
    const p0 = entryPrice(i)
    expect(p0).toBeCloseTo(2000, 9)
    expect(unprotectedPnl(i, p0)).toBeCloseTo(0, 9)
    expect(protectedPnl(i, p0)).toBeCloseTo(-1, 9)
  })

  it('is flat below the range when fully covered', () => {
    const floor = worstCasePnl(i)
    expect(protectedPnl(i, 1000)).toBeCloseTo(floor, 9)
    expect(protectedPnl(i, 1699)).toBeCloseTo(floor, 9)
    // strike ≈ 1797: lose ≈ 10% of the ETH's value plus fees
    expect(floor).toBeCloseTo(0.4875 * Math.sqrt(1700 * 1900) + 25 - 1 - 1000, 9)
    expect(unprotectedPnl(i, 0)).toBe(-1000)
  })

  it('only partly protects a partly covered buy', () => {
    const half = { ...i, notionalEth: i.ethBought / 2 }
    expect(protectedPnl(half, 1000)).toBeLessThan(protectedPnl(i, 1000))
    expect(protectedPnl(half, 1000)).toBeGreaterThan(unprotectedPnl(half, 1000))
  })
})
