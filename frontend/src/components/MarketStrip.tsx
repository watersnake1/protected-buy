import { TARGET_CHAIN_ID } from '../config/contracts'
import { useMarket } from '../hooks/useMarket'
import { fmtUsd } from '../lib/math'
import { Badge, Stat } from './ui'

export function MarketStrip() {
  const m = useMarket()
  return (
    <div className="flex flex-wrap items-center gap-x-8 gap-y-3 rounded-2xl border border-neutral-200 px-5 py-3 dark:border-neutral-800">
      <Stat label="ETH price" value={m.price ? fmtUsd(m.price) : '…'} sub="Uniswap v3 USDC/WETH 5 bps" />
      <Stat label="Panoptic TWAP" value={m.twapPrice ? fmtUsd(m.twapPrice) : '…'} sub="used for margin checks" />
      <div className="ml-auto flex items-center gap-2">
        {m.safeMode !== undefined && m.safeMode > 0 && <Badge tone="amber">Panoptic safe mode {m.safeMode}</Badge>}
        <Badge tone="blue">{TARGET_CHAIN_ID === 1 ? 'Ethereum' : 'Anvil fork'}</Badge>
      </div>
    </div>
  )
}
