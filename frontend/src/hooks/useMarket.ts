import { useReadContracts } from 'wagmi'
import { MARKET, panopticPoolAbi, TARGET_CHAIN_ID, v3PoolAbi } from '../config/contracts'
import { tickToEthPrice } from '../lib/math'

/** Live price from the router's venue (Uniswap v3 USDC/WETH 5 bps) and Panoptic's oracle state. */
export function useMarket() {
  const { data, isLoading, error } = useReadContracts({
    contracts: [
      { address: MARKET.pool, abi: v3PoolAbi, functionName: 'slot0', chainId: TARGET_CHAIN_ID },
      { address: MARKET.panopticPool, abi: panopticPoolAbi, functionName: 'getTWAP', chainId: TARGET_CHAIN_ID },
      { address: MARKET.panopticPool, abi: panopticPoolAbi, functionName: 'isSafeMode', chainId: TARGET_CHAIN_ID },
    ],
    query: { refetchInterval: 12_000 },
  })
  const slot0 = data?.[0]?.result
  const twapTick = data?.[1]?.result
  const tick = slot0?.[1]
  return {
    isLoading,
    error,
    tick,
    price: tick === undefined ? undefined : tickToEthPrice(tick),
    twapTick,
    twapPrice: twapTick === undefined ? undefined : tickToEthPrice(twapTick),
    safeMode: data?.[2]?.result,
  }
}
