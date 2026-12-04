import { createContext, useContext, useState, type ReactNode } from 'react'
import { decodeAbiParameters, erc20Abi, type Address } from 'viem'
import { useReadContract, useReadContracts } from 'wagmi'
import type { PriceCtx } from '../lib/math'
import { displaySymbol, type Token } from '../lib/tokens'
import {
  FACTORY,
  factoryAbi,
  panopticPoolAbi,
  ROUTER,
  routerAbi,
  TARGET_CHAIN,
  TARGET_CHAIN_ID,
  v3PoolAbi,
} from './contracts'

/** A market the user can pick: one router. */
export type MarketListing = { router: Address; label: string }

/** Everything the app needs about the selected market, read from its router, Panoptic pool and tokens. */
export type Market = {
  router: Address
  panopticPool: Address
  sfpm: Address
  /** Uniswap v3 pool the market lives on (and the router swaps on) */
  pool: Address
  fee: number
  tickSpacing: number
  /** The token bought and protected */
  asset: Token
  /** The token paid, and paid out by the puts */
  quote: Token
  assetIsToken0: boolean
  ctQuote: Address
  ctAsset: Address
  weth: Address
  quoterV2: Address
  priceCtx: PriceCtx
  label: string
}

type MarketsState = {
  markets: MarketListing[]
  selected?: Address
  select: (router: Address) => void
  /** The selected market, once everything about it has loaded */
  market?: Market
  isLoading: boolean
}

const LIVE = 5 // ProtectedBuyFactory.Stage.LIVE
const storageKey = `protected-buy:market:${TARGET_CHAIN_ID}`

const MarketsContext = createContext<MarketsState>({ markets: [], select: () => {}, isLoading: false })
const MarketContext = createContext<Market | undefined>(undefined)

function initialSelection(): Address | undefined {
  const fromUrl = new URLSearchParams(window.location.search).get('market')
  return (fromUrl || localStorage.getItem(storageKey) || undefined) as Address | undefined
}

export function MarketProvider({ children }: { children: ReactNode }) {
  const [choice, setChoice] = useState<Address | undefined>(initialSelection)

  // 1. the markets: from the factory, or the one configured router
  const listed = useReadContract({
    address: FACTORY,
    abi: factoryAbi,
    functionName: 'getMarkets',
    chainId: TARGET_CHAIN_ID,
    query: { enabled: !!FACTORY, refetchInterval: 60_000 },
  })
  const live = (listed.data ?? []).filter((m) => m.stage === LIVE)
  const routers: Address[] = FACTORY ? live.map((m) => m.router) : ROUTER ? [ROUTER] : []

  // labels: the tokens' symbols
  const tokenAddrs = [...new Set(live.flatMap((m) => [m.asset, m.quote]))]
  const symbols = useReadContracts({
    contracts: tokenAddrs.map(
      (a) => ({ address: a, abi: erc20Abi, functionName: 'symbol', chainId: TARGET_CHAIN_ID }) as const,
    ),
    query: { enabled: tokenAddrs.length > 0, staleTime: Infinity },
  })
  const weth = TARGET_CHAIN.addresses.weth
  const symbolOf = (a: Address) => {
    if (a.toLowerCase() === weth.toLowerCase()) return 'ETH'
    const i = tokenAddrs.indexOf(a)
    return (symbols.data?.[i]?.result as string | undefined) ?? `${a.slice(0, 6)}…`
  }

  const selected = routers.find((r) => r.toLowerCase() === choice?.toLowerCase()) ?? routers[0]
  const market = useMarketDetails(selected)
  const markets: MarketListing[] = FACTORY
    ? live.map((m) => ({ router: m.router, label: `${symbolOf(m.asset)} / ${symbolOf(m.quote)}` }))
    : routers.map((r) => ({ router: r, label: market?.label ?? 'Router' }))

  function select(router: Address) {
    setChoice(router)
    localStorage.setItem(storageKey, router)
    const url = new URL(window.location.href)
    url.searchParams.set('market', router)
    window.history.replaceState(null, '', url)
  }

  const state: MarketsState = {
    markets,
    selected,
    select,
    market,
    isLoading: listed.isLoading || (!!selected && !market),
  }
  return (
    <MarketsContext.Provider value={state}>
      <MarketContext.Provider value={market}>{children}</MarketContext.Provider>
    </MarketsContext.Provider>
  )
}

/** Read the selected router's market: tokens, orientation, pool and Panoptic contracts. */
function useMarketDetails(router?: Address): Market | undefined {
  const common = { address: router, abi: routerAbi, chainId: TARGET_CHAIN_ID } as const
  const fromRouter = useReadContracts({
    contracts: [
      { ...common, functionName: 'PANOPTIC_POOL' },
      { ...common, functionName: 'ASSET' },
      { ...common, functionName: 'QUOTE' },
      { ...common, functionName: 'ASSET_IS_TOKEN0' },
      { ...common, functionName: 'CT_QUOTE' },
      { ...common, functionName: 'CT_ASSET' },
    ],
    allowFailure: false,
    query: { enabled: !!router, staleTime: Infinity },
  })
  const [panopticPool, asset, quote, assetIsToken0, ctQuote, ctAsset] = fromRouter.data ?? []

  const fromPanoptic = useReadContracts({
    contracts: [
      { address: panopticPool, abi: panopticPoolAbi, functionName: 'SFPM', chainId: TARGET_CHAIN_ID },
      { address: panopticPool, abi: panopticPoolAbi, functionName: 'poolKey', chainId: TARGET_CHAIN_ID },
      { address: asset, abi: erc20Abi, functionName: 'symbol', chainId: TARGET_CHAIN_ID },
      { address: asset, abi: erc20Abi, functionName: 'decimals', chainId: TARGET_CHAIN_ID },
      { address: quote, abi: erc20Abi, functionName: 'symbol', chainId: TARGET_CHAIN_ID },
      { address: quote, abi: erc20Abi, functionName: 'decimals', chainId: TARGET_CHAIN_ID },
    ],
    allowFailure: false,
    query: { enabled: !!panopticPool && !!asset && !!quote, staleTime: Infinity },
  })
  const [sfpm, poolKey, assetSymbol, assetDecimals, quoteSymbol, quoteDecimals] = fromPanoptic.data ?? []
  // a v3 market's pool key is abi.encode(pool)
  const pool = poolKey ? decodeAbiParameters([{ type: 'address' }], poolKey)[0] : undefined

  const fromPool = useReadContracts({
    contracts: [
      { address: pool, abi: v3PoolAbi, functionName: 'fee', chainId: TARGET_CHAIN_ID },
      { address: pool, abi: v3PoolAbi, functionName: 'tickSpacing', chainId: TARGET_CHAIN_ID },
    ],
    allowFailure: false,
    query: { enabled: !!pool, staleTime: Infinity },
  })
  const [fee, tickSpacing] = fromPool.data ?? []

  if (
    !router ||
    !panopticPool ||
    !asset ||
    !quote ||
    assetIsToken0 === undefined ||
    !ctQuote ||
    !ctAsset ||
    !sfpm ||
    !pool ||
    assetSymbol === undefined ||
    assetDecimals === undefined ||
    quoteSymbol === undefined ||
    quoteDecimals === undefined ||
    fee === undefined ||
    tickSpacing === undefined
  ) {
    return undefined
  }
  const weth = TARGET_CHAIN.addresses.weth
  const token = (address: Address, symbol: string, decimals: number): Token => ({
    address,
    symbol,
    decimals,
    isWeth: address.toLowerCase() === weth.toLowerCase(),
  })
  const assetToken = token(asset, assetSymbol, assetDecimals)
  const quoteToken = token(quote, quoteSymbol, quoteDecimals)
  return {
    router,
    panopticPool,
    sfpm,
    pool,
    fee,
    tickSpacing,
    asset: assetToken,
    quote: quoteToken,
    assetIsToken0,
    ctQuote,
    ctAsset,
    weth,
    quoterV2: TARGET_CHAIN.addresses.quoterV2,
    priceCtx: { assetIsToken0, assetDecimals, quoteDecimals },
    label: `${displaySymbol(assetToken)} / ${displaySymbol(quoteToken)}`,
  }
}

/** The market list and selection (always available). */
export function useMarkets(): MarketsState {
  return useContext(MarketsContext)
}

/** The selected market. Only for components rendered once it has loaded (see `MarketGate` in App). */
export function useMarketConfig(): Market {
  const m = useContext(MarketContext)
  if (!m) throw new Error('useMarketConfig: no market loaded')
  return m
}
