import { useReadContracts } from 'wagmi'
import { ROUTER, routerAbi, TARGET_CHAIN_ID } from '../config/contracts'

/** Router parameters (grid, width, reserve bounds, fees) and pause state. */
export function useRouterState() {
  const { data, isLoading } = useReadContracts({
    contracts: [
      { address: ROUTER, abi: routerAbi, functionName: 'params', chainId: TARGET_CHAIN_ID },
      { address: ROUTER, abi: routerAbi, functionName: 'entriesPaused', chainId: TARGET_CHAIN_ID },
    ],
    query: { enabled: !!ROUTER, refetchInterval: 30_000 },
  })
  return { params: data?.[0]?.result, paused: data?.[1]?.result, isLoading }
}

export type RouterParams = NonNullable<ReturnType<typeof useRouterState>['params']>
