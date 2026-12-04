import { createContext, useContext, type ReactNode } from 'react'
import type { Address } from 'viem'
import { useReadContract, useReadContracts } from 'wagmi'
import type { Venue } from './addresses'
import { panopticPoolAbi, ROUTER, routerAbi, TARGET_CHAIN, TARGET_CHAIN_ID } from './contracts'

/** Addresses the app talks to on the target chain. Panoptic's come from the router, so any deployment works. */
export type MarketConfig = Venue & {
  panopticPool?: Address
  ctUsdc?: Address
  ctWeth?: Address
  sfpm?: Address
}

const MarketContext = createContext<MarketConfig>(TARGET_CHAIN.venue)

export function MarketProvider({ children }: { children: ReactNode }) {
  const venue: Venue = TARGET_CHAIN.venue
  const common = { address: ROUTER, abi: routerAbi, chainId: TARGET_CHAIN_ID } as const
  const fromRouter = useReadContracts({
    contracts: [
      { ...common, functionName: 'PANOPTIC_POOL' },
      { ...common, functionName: 'CT_USDC' },
      { ...common, functionName: 'CT_WETH' },
    ],
    query: { enabled: !!ROUTER, staleTime: Infinity },
  })
  const panopticPool = (fromRouter.data?.[0]?.result as Address | undefined) ?? venue.panopticPool
  const sfpm = useReadContract({
    address: panopticPool,
    abi: panopticPoolAbi,
    functionName: 'SFPM',
    chainId: TARGET_CHAIN_ID,
    query: { enabled: !!panopticPool, staleTime: Infinity },
  })

  const value: MarketConfig = {
    ...venue,
    panopticPool,
    ctUsdc: fromRouter.data?.[1]?.result as Address | undefined,
    ctWeth: fromRouter.data?.[2]?.result as Address | undefined,
    sfpm: sfpm.data,
  }
  return <MarketContext.Provider value={value}>{children}</MarketContext.Provider>
}

export function useMarketConfig(): MarketConfig {
  return useContext(MarketContext)
}
