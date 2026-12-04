import type { Address } from 'viem'
import { useReadContract, useReadContracts } from 'wagmi'
import { collateralTrackerAbi, ROUTER, routerAbi, TARGET_CHAIN_ID } from '../config/contracts'
import { useMarketConfig } from '../config/market'

const RehedgeMode = { NONE: 0, TRAILING_PCT: 1, FIXED_FLOOR: 2 } as const

export type PositionData = {
  id: bigint
  bucketId: number
  /** Bucket the position effectively sits in after following rehedge successors */
  effectiveBucketId: number
  legIndex: number
  mode: number
  floorBps: number
  notional: bigint
  equityEth: bigint
  maintenanceEth: bigint
  holdingsUsdc: bigint
  holdingsWeth: bigint
  claimableUsdc: bigint
  claimableWeth: bigint
  bucket?: BucketData
}

export type BucketData = {
  id: number
  strike: number
  status: number
  slotMask: number
  totalNotional: bigint
  successorTrailing: number
  successorFixed: number
}

const signed = (x: bigint | undefined, abs: bigint | undefined) =>
  x === undefined || abs === undefined ? 0n : x < 0n ? -abs : abs
const abs = (x: bigint) => (x < 0n ? -x : x)

/**
 * Positions whose receipt `owner` holds. Position ids are sequential, so ownership is found with one multicall over
 * `ownerOf(1..nextPositionId-1)`; details, buckets (following rehedge successors) and share values follow.
 */
export function useOwnedPositions(owner?: Address) {
  const m = useMarketConfig()
  const enabled = !!ROUTER && !!owner
  const common = { address: ROUTER, abi: routerAbi, chainId: TARGET_CHAIN_ID } as const

  const next = useReadContract({
    ...common,
    functionName: 'nextPositionId',
    query: { enabled, refetchInterval: 15_000 },
  })
  const ids: bigint[] = []
  for (let i = 1n; next.data !== undefined && i < next.data; i++) ids.push(i)

  const owners = useReadContracts({
    contracts: ids.map((id) => ({ ...common, functionName: 'ownerOf', args: [id] }) as const),
    query: { enabled: enabled && ids.length > 0, refetchInterval: 15_000 },
  })
  const mine = ids.filter(
    (_, i) => (owners.data?.[i]?.result as Address | undefined)?.toLowerCase() === owner?.toLowerCase(),
  )

  const details = useReadContracts({
    contracts: mine.flatMap(
      (id) =>
        [
          { ...common, functionName: 'getPosition', args: [id] },
          { ...common, functionName: 'positionEquityEth', args: [id] },
          { ...common, functionName: 'positionClaimShares', args: [id] },
        ] as const,
    ),
    query: { enabled: mine.length > 0, refetchInterval: 15_000 },
  })

  const raw = mine.map((id, i) => {
    const p = details.data?.[3 * i]?.result as
      | {
          bucketId: number
          legIndex: number
          mode: number
          floorBps: number
          notional: bigint
          claimableUsdc: bigint
          claimableWeth: bigint
        }
      | undefined
    const eq = details.data?.[3 * i + 1]?.result as readonly [bigint, bigint] | undefined
    const sh = details.data?.[3 * i + 2]?.result as readonly [bigint, bigint] | undefined
    return { id, p, eq, sh }
  })

  // buckets, then one level of successors (rehedges); deeper chains resolve on the next interaction on-chain
  const bucketIds = [...new Set(raw.flatMap((r) => (r.p ? [r.p.bucketId] : [])))]
  const buckets = useReadContracts({
    contracts: bucketIds.map((b) => ({ ...common, functionName: 'getBucket', args: [b] }) as const),
    query: { enabled: bucketIds.length > 0, refetchInterval: 15_000 },
  })
  const bucketMap = new Map<number, BucketData>()
  bucketIds.forEach((b, i) => {
    const r = buckets.data?.[i]?.result as Omit<BucketData, 'id'> | undefined
    if (r) bucketMap.set(b, { ...r, id: b })
  })
  const successorIds = [
    ...new Set(
      raw.flatMap((r) => {
        const b = r.p ? bucketMap.get(r.p.bucketId) : undefined
        if (!b || !r.p) return []
        const s =
          r.p.mode === RehedgeMode.TRAILING_PCT
            ? b.successorTrailing
            : r.p.mode === RehedgeMode.FIXED_FLOOR
              ? b.successorFixed
              : 0
        return s && !bucketMap.has(s) ? [s] : []
      }),
    ),
  ]
  const successors = useReadContracts({
    contracts: successorIds.map((b) => ({ ...common, functionName: 'getBucket', args: [b] }) as const),
    query: { enabled: successorIds.length > 0, refetchInterval: 15_000 },
  })
  successorIds.forEach((b, i) => {
    const r = successors.data?.[i]?.result as Omit<BucketData, 'id'> | undefined
    if (r) bucketMap.set(b, { ...r, id: b })
  })

  // share balances -> token amounts
  const shareReads = raw.flatMap((r) => [
    {
      address: m.ctUsdc,
      abi: collateralTrackerAbi,
      functionName: 'convertToAssets',
      args: [abs(r.sh?.[0] ?? 0n)],
      chainId: TARGET_CHAIN_ID,
    } as const,
    {
      address: m.ctWeth,
      abi: collateralTrackerAbi,
      functionName: 'convertToAssets',
      args: [abs(r.sh?.[1] ?? 0n)],
      chainId: TARGET_CHAIN_ID,
    } as const,
    {
      address: m.ctUsdc,
      abi: collateralTrackerAbi,
      functionName: 'convertToAssets',
      args: [abs(r.p?.claimableUsdc ?? 0n)],
      chainId: TARGET_CHAIN_ID,
    } as const,
    {
      address: m.ctWeth,
      abi: collateralTrackerAbi,
      functionName: 'convertToAssets',
      args: [abs(r.p?.claimableWeth ?? 0n)],
      chainId: TARGET_CHAIN_ID,
    } as const,
  ])
  const assets = useReadContracts({
    contracts: shareReads,
    query: { enabled: shareReads.length > 0 && !!m.ctUsdc && !!m.ctWeth, refetchInterval: 15_000 },
  })

  const positions: PositionData[] = raw.flatMap((r, i) => {
    if (!r.p || !r.eq || !r.sh) return []
    const b = bucketMap.get(r.p.bucketId)
    const succ =
      b && r.p.mode === RehedgeMode.TRAILING_PCT
        ? b.successorTrailing
        : b && r.p.mode === RehedgeMode.FIXED_FLOOR
          ? b.successorFixed
          : 0
    const effectiveBucketId = succ && bucketMap.has(succ) ? succ : r.p.bucketId
    const a = (k: number) => assets.data?.[4 * i + k]?.result as bigint | undefined
    return [
      {
        id: r.id,
        bucketId: r.p.bucketId,
        effectiveBucketId,
        legIndex: r.p.legIndex,
        mode: r.p.mode,
        floorBps: r.p.floorBps,
        notional: r.p.notional,
        equityEth: r.eq[0],
        maintenanceEth: r.eq[1],
        holdingsUsdc: signed(r.sh[0], a(0)),
        holdingsWeth: signed(r.sh[1], a(1)),
        claimableUsdc: signed(r.p.claimableUsdc, a(2)),
        claimableWeth: signed(r.p.claimableWeth, a(3)),
        bucket: bucketMap.get(effectiveBucketId),
      },
    ]
  })

  return {
    positions,
    isLoading: next.isLoading || owners.isLoading || details.isLoading,
    scanned: ids.length,
  }
}
