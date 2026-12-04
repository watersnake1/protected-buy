import { useReadContract, useReadContracts } from 'wagmi'
import { panopticPoolAbi, TARGET_CHAIN_ID, v3PoolAbi } from '../config/contracts'
import { useMarketConfig } from '../config/market'
import { tickToEthPrice } from '../lib/math'

/** Live price from the router's venue (Uniswap v3 USDC/WETH 5 bps) and Panoptic's oracle state. */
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
    query: { enabled: !!m.panopticPool, refetchInterval: 12_000 },
  })
  const tick = slot0.data?.[1]
  const twapTick = panoptic.data?.[0]?.result
  return {
    isLoading: slot0.isLoading,
    error: slot0.error,
    tick,
    price: tick === undefined ? undefined : tickToEthPrice(tick),
    twapTick,
    twapPrice: twapTick === undefined ? undefined : tickToEthPrice(twapTick),
    safeMode: panoptic.data?.[1]?.result,
  }
}
