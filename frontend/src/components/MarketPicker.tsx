import { useMarkets } from '../config/market'

/** Which market (router) the page shows. A plain label when there is only one. */
export function MarketPicker() {
  const { markets, selected, select } = useMarkets()
  if (markets.length === 0) return null
  if (markets.length === 1) {
    return (
      <span className="rounded-lg border border-neutral-300 px-3 py-2 text-sm font-medium dark:border-neutral-700">
        {markets[0].label}
      </span>
    )
  }
  return (
    <label className="flex items-center gap-2 text-sm">
      <span className="text-neutral-500">Market</span>
      <select
        className="rounded-lg border border-neutral-300 bg-transparent px-3 py-2 font-medium dark:border-neutral-700 dark:bg-neutral-900"
        value={selected}
        onChange={(e) => select(e.target.value as `0x${string}`)}
      >
        {markets.map((m) => (
          <option key={m.router} value={m.router}>
            {m.label}
          </option>
        ))}
      </select>
    </label>
  )
}
