import { useReadContract } from 'wagmi'
import { mainnet as mainnetChain } from 'wagmi/chains'
import { ethUsdcPoolKey, mainnet } from '../config/addresses'
import { poolId, sqrtPriceX96ToPrice, stateViewAbi } from '../lib/uniswap'

const ETH_USDC_POOL_ID = poolId(ethUsdcPoolKey)

/** Live ETH price from the Uniswap v4 ETH/USDC 5 bps pool the router swaps on. */
export function PoolPrice() {
  const { data, isLoading, error } = useReadContract({
    chainId: mainnetChain.id,
    address: mainnet.v4StateView,
    abi: stateViewAbi,
    functionName: 'getSlot0',
    args: [ETH_USDC_POOL_ID],
    query: { refetchInterval: 12_000 },
  })

  if (isLoading) return <p className="text-neutral-500">Loading pool price…</p>
  if (error || !data) return <p className="text-red-600">Could not read the pool price.</p>

  const [sqrtPriceX96, tick] = data
  const price = sqrtPriceX96ToPrice(sqrtPriceX96, 18, 6)

  return (
    <div>
      <p className="text-3xl font-semibold">
        {price.toLocaleString(undefined, { style: 'currency', currency: 'USD', maximumFractionDigits: 2 })}
      </p>
      <p className="text-sm text-neutral-500">ETH/USDC · Uniswap v4 5 bps · tick {tick}</p>
    </div>
  )
}
