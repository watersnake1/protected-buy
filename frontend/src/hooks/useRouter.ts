import { useReadContracts } from 'wagmi'
import { routerAbi, TARGET_CHAIN_ID } from '../config/contracts'
import { useMarketConfig } from '../config/market'

/** The selected router's parameters (grid, width, reserve bounds, fees) and pause state. */
export function useRouterState() {
  const { router } = useMarketConfig()
  const { data, isLoading } = useReadContracts({
    contracts: [
      { address: router, abi: routerAbi, functionName: 'params', chainId: TARGET_CHAIN_ID },
      { address: router, abi: routerAbi, functionName: 'entriesPaused', chainId: TARGET_CHAIN_ID },
    ],
    query: { refetchInterval: 30_000 },
  })
  return { params: data?.[0]?.result, paused: data?.[1]?.result, isLoading }
}

export type RouterParams = NonNullable<ReturnType<typeof useRouterState>['params']>
