import { TARGET_CHAIN } from '../config/contracts'
import { useMarketConfig } from '../config/market'
import { useMarket } from '../hooks/useMarket'
import { displaySymbol, fmtValue } from '../lib/tokens'
import { Badge, Stat } from './ui'

export function MarketStrip() {
  const m = useMarketConfig()
  const p = useMarket()
  const asset = displaySymbol(m.asset)
  return (
    <div className="flex flex-wrap items-center gap-x-8 gap-y-3 rounded-2xl border border-neutral-200 px-5 py-3 dark:border-neutral-800">
      <Stat
        label={`${asset} price`}
        value={p.price ? fmtValue(p.price, m.quote) : '…'}
        sub={`Uniswap v3 ${m.asset.symbol}/${m.quote.symbol} ${m.fee / 100} bps`}
      />
      <Stat
        label="Panoptic TWAP"
        value={p.twapPrice ? fmtValue(p.twapPrice, m.quote) : '…'}
        sub="used for margin checks"
      />
      <div className="ml-auto flex items-center gap-2">
        {p.safeMode !== undefined && p.safeMode > 0 && <Badge tone="amber">Panoptic safe mode {p.safeMode}</Badge>}
        <Badge tone="blue">{TARGET_CHAIN.name}</Badge>
      </div>
    </div>
  )
}
