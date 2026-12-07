import { encodeAbiParameters, parseUnits } from 'viem'
import { useReadContract } from 'wagmi'
import { quoterAbi, routerAbi, sfpmAbi, TARGET_CHAIN_ID } from '../config/contracts'
import { useMarketConfig } from '../config/market'
import {
  halfRange,
  isOutOfTheMoney,
  leftRight,
  liquidityToAsset,
  rangePrices,
  sqrtPriceX96ToTick,
  strikeFor,
  tickToPrice,
  toUnits,
} from '../lib/math'
import { isUsd, type Token } from '../lib/tokens'
import type { RouterParams } from './useRouter'

/** Panoptic's maxSpread: buyers may remove at most 9x the liquidity left in the chunk. */
const ASSUMED_MAX_SPREAD = 9
const RUNGS = [10_000, 7500, 5000, 2500]

export type BuyQuote = ReturnType<typeof useBuyQuote>

/** The buy form's inputs that shape the quote, shared by the buy panel and the P&L chart. */
export interface BuyDraft {
  amount: string
  floorBps: number
  reservePct: string
}

/** A starting draft for a market: 1,000 of a dollar quote, 1 of anything else. */
export function defaultDraft(quote?: Token): BuyDraft {
  return { amount: !quote || isUsd(quote) ? '1000' : '1', floorBps: 9000, reservePct: '5' }
}

/** Quote amount in base units and reserve (bps) for a draft; 0 when a field doesn't parse. */
export function draftArgs(d: BuyDraft, quoteDecimals: number): { quoteIn: bigint; reserveBps: number } {
  let quoteIn = 0n
  try {
    quoteIn = d.amount.trim() ? parseUnits(d.amount.trim(), quoteDecimals) : 0n
  } catch {
    quoteIn = 0n
  }
  return { quoteIn, reserveBps: Math.round(Number(d.reservePct) * 100) || 0 }
}

/** Off-chain preview of protectedBuy: replicates the router's reserve split, strike choice and coverage ladder. */
export function useBuyQuote(quoteIn: bigint, floorBps: number, reserveBps: number, params?: RouterParams) {
  const m = useMarketConfig()
  const ctx = m.priceCtx
  // Panoptic keys Uniswap v3 pools in the SFPM by abi.encode(pool)
  const poolKey = encodeAbiParameters([{ type: 'address' }], [m.pool])
  const share = BigInt(params?.quoteReserveShareBps ?? 5000)
  const reserveQuote = (quoteIn * BigInt(reserveBps) * share) / 100_000_000n
  const swapIn = quoteIn - reserveQuote

  const quote = useReadContract({
    address: m.quoterV2,
    abi: quoterAbi,
    functionName: 'quoteExactInputSingle',
    args: [
      { tokenIn: m.quote.address, tokenOut: m.asset.address, amountIn: swapIn, fee: m.fee, sqrtPriceLimitX96: 0n },
    ],
    chainId: TARGET_CHAIN_ID,
    query: { enabled: swapIn > 0n, refetchInterval: 15_000 },
  })

  const assetOut = quote.data?.[0]
  const tickAfter = quote.data ? sqrtPriceX96ToTick(quote.data[1]) : undefined
  const grid = params?.gridSpacing
  const width = params?.width
  const strike = tickAfter !== undefined && grid ? strikeFor(tickAfter, floorBps, grid, m.assetIsToken0) : undefined
  const half = width ? halfRange(width, m.tickSpacing) : undefined
  const tickLower = strike !== undefined && half !== undefined ? strike - half : undefined
  const tickUpper = strike !== undefined && half !== undefined ? strike + half : undefined

  const liquidity = useReadContract({
    address: m.sfpm,
    abi: sfpmAbi,
    functionName: 'getAccountLiquidity',
    // tokenType: the puts move the quote token
    args: [poolKey, m.panopticPool, m.assetIsToken0 ? 1n : 0n, tickLower ?? 0, tickUpper ?? 0],
    chainId: TARGET_CHAIN_ID,
    query: { enabled: tickLower !== undefined, refetchInterval: 30_000 },
  })
  const bucketId = useReadContract({
    address: m.router,
    abi: routerAbi,
    functionName: 'liveBucketAt',
    args: [strike ?? 0],
    chainId: TARGET_CHAIN_ID,
    query: { enabled: strike !== undefined },
  })

  let sellerAsset: number | undefined
  let boughtAsset: number | undefined
  let maxBuyAsset: number | undefined
  if (liquidity.data !== undefined && tickLower !== undefined && tickUpper !== undefined) {
    const [net, removed] = leftRight(liquidity.data)
    sellerAsset = liquidityToAsset(net, tickLower, tickUpper, ctx)
    boughtAsset = liquidityToAsset(removed, tickLower, tickUpper, ctx)
    // after buying b: (removed + b) / (net - b) <= S  =>  b <= (S * net - removed) / (1 + S)
    maxBuyAsset = Math.max(0, (ASSUMED_MAX_SPREAD * sellerAsset - boughtAsset) / (1 + ASSUMED_MAX_SPREAD))
  }

  const assetOutNum = assetOut === undefined ? undefined : toUnits(assetOut, ctx.assetDecimals)
  const expectedCoverageBps =
    assetOutNum !== undefined && maxBuyAsset !== undefined
      ? (RUNGS.find((r) => (assetOutNum * r) / 10_000 <= maxBuyAsset) ?? 0)
      : undefined
  const reserveAssetShare = BigInt(10_000 - (params?.quoteReserveShareBps ?? 5000))
  const reserveAsset =
    assetOut === undefined ? undefined : (assetOut * BigInt(reserveBps) * reserveAssetShare) / 100_000_000n
  const insuranceFeeAsset =
    assetOut !== undefined && params ? (assetOut * BigInt(params.insuranceFeeBps)) / 10_000n : undefined
  const range = strike !== undefined && half !== undefined ? rangePrices(strike, half, ctx) : undefined
  // Panoptic's commission (~3 bps of the notional at the strike) + the router's insurance fee
  const feesQuote =
    assetOutNum !== undefined && range && insuranceFeeAsset !== undefined && tickAfter !== undefined
      ? assetOutNum * range.strike * 0.0003 +
        toUnits(insuranceFeeAsset, ctx.assetDecimals) * tickToPrice(tickAfter, ctx)
      : undefined

  return {
    isLoading: quote.isLoading,
    error: quote.error,
    reserveQuote,
    swapIn,
    assetOut,
    reserveAsset,
    assetToWallet: assetOut !== undefined && reserveAsset !== undefined ? assetOut - reserveAsset : undefined,
    insuranceFeeAsset,
    feesQuote,
    tickAfter,
    strike,
    tickLower,
    tickUpper,
    floorPrice: range?.strike,
    /** Highest asset price at which the put has value (top of the chunk) */
    rangeTopPrice: range?.high,
    /** Below this asset price the put pays like a vanilla put */
    rangeBottomPrice: range?.low,
    outOfTheMoney:
      strike !== undefined && half !== undefined && tickAfter !== undefined
        ? isOutOfTheMoney(strike, half, tickAfter, m.assetIsToken0)
        : undefined,
    sellerAsset,
    boughtAsset,
    maxBuyAsset,
    expectedCoverageBps,
    existingBucket: bucketId.data ? Number(bucketId.data) : 0,
  }
}
