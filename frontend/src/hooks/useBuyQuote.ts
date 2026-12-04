import { encodeAbiParameters, parseUnits } from 'viem'
import { useReadContract } from 'wagmi'
import { POOL_FEE, quoterAbi, ROUTER, routerAbi, sfpmAbi, TARGET_CHAIN_ID, TICK_SPACING } from '../config/contracts'
import { useMarketConfig } from '../config/market'
import {
  halfRange,
  isOutOfTheMoney,
  leftRight,
  liquidityToEth,
  sqrtPriceX96ToTick,
  strikeFor,
  tickToEthPrice,
  toEth,
} from '../lib/math'
import type { RouterParams } from './useRouter'

/** Panoptic's maxSpread for this market: buyers may remove at most 9x the liquidity left in the chunk. */
const ASSUMED_MAX_SPREAD = 9
const RUNGS = [10_000, 7500, 5000, 2500]

export type BuyQuote = ReturnType<typeof useBuyQuote>

/** The buy form's inputs that shape the quote, shared by the buy panel and the P&L chart. */
export interface BuyDraft {
  amount: string
  floorBps: number
  reservePct: string
}

export const DEFAULT_DRAFT: BuyDraft = { amount: '1000', floorBps: 9000, reservePct: '5' }

/** USDC in (6 dp) and reserve (bps) for a draft; 0 when a field doesn't parse. */
export function draftArgs(d: BuyDraft): { usdcIn: bigint; reserveBps: number } {
  let usdcIn = 0n
  try {
    usdcIn = d.amount.trim() ? parseUnits(d.amount.trim(), 6) : 0n
  } catch {
    usdcIn = 0n
  }
  return { usdcIn, reserveBps: Math.round(Number(d.reservePct) * 100) || 0 }
}

/** Off-chain preview of protectedBuy: replicates the router's reserve split, strike choice and coverage ladder. */
export function useBuyQuote(usdcIn: bigint, floorBps: number, reserveBps: number, params?: RouterParams) {
  const m = useMarketConfig()
  // Panoptic keys Uniswap v3 pools in the SFPM by abi.encode(pool)
  const poolKey = encodeAbiParameters([{ type: 'address' }], [m.pool])
  const share = BigInt(params?.usdcReserveShareBps ?? 5000)
  const reserveUsdc = (usdcIn * BigInt(reserveBps) * share) / 100_000_000n
  const swapIn = usdcIn - reserveUsdc

  const quote = useReadContract({
    address: m.quoterV2,
    abi: quoterAbi,
    functionName: 'quoteExactInputSingle',
    args: [{ tokenIn: m.usdc, tokenOut: m.weth, amountIn: swapIn, fee: POOL_FEE, sqrtPriceLimitX96: 0n }],
    chainId: TARGET_CHAIN_ID,
    query: { enabled: swapIn > 0n, refetchInterval: 15_000 },
  })

  const ethOut = quote.data?.[0]
  const tickAfter = quote.data ? sqrtPriceX96ToTick(quote.data[1]) : undefined
  const grid = params?.gridSpacing
  const width = params?.width
  const strike = tickAfter !== undefined && grid ? strikeFor(tickAfter, floorBps, grid) : undefined
  const half = width ? halfRange(width, TICK_SPACING) : undefined
  const tickLower = strike !== undefined && half !== undefined ? strike - half : undefined
  const tickUpper = strike !== undefined && half !== undefined ? strike + half : undefined

  const liquidity = useReadContract({
    address: m.sfpm,
    abi: sfpmAbi,
    functionName: 'getAccountLiquidity',
    args: [poolKey, m.panopticPool!, 0n, tickLower ?? 0, tickUpper ?? 0],
    chainId: TARGET_CHAIN_ID,
    query: { enabled: tickLower !== undefined && !!m.sfpm && !!m.panopticPool, refetchInterval: 30_000 },
  })
  const bucketId = useReadContract({
    address: ROUTER,
    abi: routerAbi,
    functionName: 'liveBucketAt',
    args: [strike ?? 0],
    chainId: TARGET_CHAIN_ID,
    query: { enabled: !!ROUTER && strike !== undefined },
  })

  let sellerEth: number | undefined
  let boughtEth: number | undefined
  let maxBuyEth: number | undefined
  if (liquidity.data !== undefined && tickLower !== undefined && tickUpper !== undefined) {
    const [net, removed] = leftRight(liquidity.data)
    sellerEth = liquidityToEth(net, tickLower, tickUpper)
    boughtEth = liquidityToEth(removed, tickLower, tickUpper)
    // after buying b: (removed + b) / (net - b) <= S  =>  b <= (S * net - removed) / (1 + S)
    maxBuyEth = Math.max(0, (ASSUMED_MAX_SPREAD * sellerEth - boughtEth) / (1 + ASSUMED_MAX_SPREAD))
  }

  const ethOutNum = ethOut === undefined ? undefined : toEth(ethOut)
  const expectedCoverageBps =
    ethOutNum !== undefined && maxBuyEth !== undefined
      ? (RUNGS.find((r) => (ethOutNum * r) / 10_000 <= maxBuyEth) ?? 0)
      : undefined
  const reserveEthShare = BigInt(10_000 - (params?.usdcReserveShareBps ?? 5000))
  const reserveEth = ethOut === undefined ? undefined : (ethOut * BigInt(reserveBps) * reserveEthShare) / 100_000_000n
  const insuranceFeeEth =
    ethOut !== undefined && params ? (ethOut * BigInt(params.insuranceFeeBps)) / 10_000n : undefined
  const floorPrice = strike === undefined ? undefined : tickToEthPrice(strike)
  // Panoptic's commission (~3 bps of the notional at the strike) + the router's insurance fee
  const feesUsd =
    ethOutNum !== undefined && floorPrice !== undefined && insuranceFeeEth !== undefined && tickAfter !== undefined
      ? ethOutNum * floorPrice * 0.0003 + toEth(insuranceFeeEth) * tickToEthPrice(tickAfter)
      : undefined

  return {
    isLoading: quote.isLoading,
    error: quote.error,
    reserveUsdc,
    swapIn,
    ethOut,
    reserveEth,
    ethToWallet: ethOut !== undefined && reserveEth !== undefined ? ethOut - reserveEth : undefined,
    insuranceFeeEth,
    feesUsd,
    tickAfter,
    strike,
    tickLower,
    tickUpper,
    floorPrice,
    /** Highest ETH price at which the put has value (top of the chunk) */
    rangeTopPrice: tickLower === undefined ? undefined : tickToEthPrice(tickLower),
    /** Below this ETH price the put pays like a vanilla put */
    rangeBottomPrice: tickUpper === undefined ? undefined : tickToEthPrice(tickUpper),
    outOfTheMoney:
      strike !== undefined && half !== undefined && tickAfter !== undefined
        ? isOutOfTheMoney(strike, half, tickAfter)
        : undefined,
    sellerEth,
    boughtEth,
    maxBuyEth,
    expectedCoverageBps,
    existingBucket: bucketId.data ? Number(bucketId.data) : 0,
  }
}
