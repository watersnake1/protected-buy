import { describe, expect, it } from 'vitest'
import { ethUsdcPoolKey } from '../config/addresses'
import { poolId, sqrtPriceX96ToPrice } from './uniswap'

describe('uniswap helpers', () => {
  it('computes the mainnet ETH/USDC 5 bps v4 pool id', () => {
    expect(poolId(ethUsdcPoolKey)).toBe('0x21c67e77068de97969ba93d4aab21826d33ca12bb9f565d8496e8fda8a82ca27')
  })

  it('converts sqrtPriceX96 to a USDC-per-ETH price', () => {
    // Observed on mainnet: tick -202681, about 1,578 USDC per ETH.
    const price = sqrtPriceX96ToPrice(3147308353372475097199014n, 18, 6)
    expect(price).toBeGreaterThan(1_570)
    expect(price).toBeLessThan(1_590)
  })
})
