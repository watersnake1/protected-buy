import { useReadContract, useReadContracts } from 'wagmi'
import { panopticPoolAbi, TARGET_CHAIN_ID, v3PoolAbi } from '../config/contracts'
import { useMarketConfig } from '../config/market'
import { tickToPrice } from '../lib/math'

/** Live asset price (in quote units) from the market's Uniswap v3 pool, and Panoptic's oracle state. */
export function useMarket() {
  const m = useMarketConfig()
  const slot0 = useReadContract({
    address: m.pool,
    abi: v3PoolAbi,
    functionName: 'slot0',
    chainId: TARGET_CHAIN_ID,
    query: { refetchInterval: 12_000 },
  })
  const panoptic = useReadContracts({
    contracts: [
      { address: m.panopticPool, abi: panopticPoolAbi, functionName: 'getTWAP', chainId: TARGET_CHAIN_ID },
      { address: m.panopticPool, abi: panopticPoolAbi, functionName: 'isSafeMode', chainId: TARGET_CHAIN_ID },
    ],
    query: { refetchInterval: 12_000 },
  })
  const tick = slot0.data?.[1]
  const twapTick = panoptic.data?.[0]?.result
  return {
    isLoading: slot0.isLoading,
    error: slot0.error,
    tick,
    price: tick === undefined ? undefined : tickToPrice(tick, m.priceCtx),
    twapTick,
    twapPrice: twapTick === undefined ? undefined : tickToPrice(twapTick, m.priceCtx),
    safeMode: panoptic.data?.[1]?.result,
  }
}
