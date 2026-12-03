import { describe, expect, it } from 'vitest'
import {
  halfRange,
  isOutOfTheMoney,
  leftRight,
  liquidityToEth,
  snap,
  sqrtPriceX96ToTick,
  strikeFor,
  tickOffsetForBps,
  tickToEthPrice,
} from './math'

// Expected values match contracts/test/unit/BucketLib.t.sol.
describe('strike math (mirrors BucketLib)', () => {
  it('computes tick offsets for floors', () => {
    expect(tickOffsetForBps(9000)).toBe(1054)
    expect(tickOffsetForBps(7500)).toBe(2877)
    expect(tickOffsetForBps(10_000)).toBe(0)
  })

  it('snaps to the grid like Solidity', () => {
    expect(snap(1054, 250)).toBe(1000)
    expect(snap(1125, 250)).toBe(1250)
    expect(snap(1124, 250)).toBe(1000)
    expect(snap(-1054, 250)).toBe(-1000)
    expect(snap(-1126, 250)).toBe(-1250)
  })

  it('picks the router strike and checks moneyness', () => {
    expect(strikeFor(202_686, 9000, 250)).toBe(203_750)
    expect(halfRange(96, 10)).toBe(480)
    expect(isOutOfTheMoney(2000, 480, 1519)).toBe(true)
    expect(isOutOfTheMoney(2000, 480, 1520)).toBe(false)
  })
})

describe('prices', () => {
  it('converts ticks to ETH prices', () => {
    expect(tickToEthPrice(202_658)).toBeGreaterThan(1575)
    expect(tickToEthPrice(202_658)).toBeLessThan(1595)
  })

  it('converts sqrt prices to ticks', () => {
    // observed on mainnet: sqrtPriceX96 1993959177466186180939556096844742 at tick 202676
    expect(sqrtPriceX96ToTick(1993959177466186180939556096844742n)).toBe(202_676)
  })

  it('splits LeftRight words and converts liquidity to ETH', () => {
    const [right, left] = leftRight((5n << 128n) | 7n)
    expect(right).toBe(7n)
    expect(left).toBe(5n)
    // 1 ETH of liquidity over a range: L = amount1 / (sqrtU - sqrtL)
    const tl = 203_270
    const tu = 204_230
    const L = BigInt(Math.round(1e18 / (Math.pow(1.0001, tu / 2) - Math.pow(1.0001, tl / 2))))
    expect(liquidityToEth(L, tl, tu)).toBeCloseTo(1, 6)
  })
})
