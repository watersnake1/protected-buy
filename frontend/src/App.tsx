import { useState } from 'react'
import { BuyPanel } from './components/BuyPanel'
import { ConnectButton } from './components/ConnectButton'
import { MarketPicker } from './components/MarketPicker'
import { MarketStrip } from './components/MarketStrip'
import { PnlChart } from './components/PnlChart'
import { PositionsPanel } from './components/PositionsPanel'
import { Notice } from './components/ui'
import { ANVIL_FORK } from './config/addresses'
import { FACTORY, ROUTER, TARGET_CHAIN, TARGET_CHAIN_ID } from './config/contracts'
import { useMarkets, type Market } from './config/market'
import { defaultDraft, type BuyDraft } from './hooks/useBuyQuote'

export default function App() {
  const { markets, market, isLoading } = useMarkets()
  return (
    <div className="mx-auto flex min-h-screen max-w-6xl flex-col gap-6 p-4 sm:p-6">
      <header className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h1 className="text-xl font-semibold">Protected Buy</h1>
          <p className="text-sm text-neutral-500">Buy a token and a Panoptic put under it, in one transaction.</p>
        </div>
        <div className="flex flex-wrap items-center gap-3">
          <MarketPicker />
          <ConnectButton />
        </div>
      </header>

      {!FACTORY && !ROUTER ? (
        <NotConfigured />
      ) : market ? (
        <MarketView key={market.router} market={market} />
      ) : isLoading ? (
        <p className="text-sm text-neutral-500">Loading markets…</p>
      ) : markets.length === 0 ? (
        <Notice tone="blue">The factory on {TARGET_CHAIN.name} has no live markets yet.</Notice>
      ) : (
        <Notice tone="red">Could not read this market from {TARGET_CHAIN.name}.</Notice>
      )}
    </div>
  )
}

/** The selected market's page. Keyed by router, so switching markets starts from fresh state. */
function MarketView({ market }: { market: Market }) {
  const [draft, setDraft] = useState<BuyDraft>(() => defaultDraft(market.quote))
  return (
    <>
      <MarketStrip />
      <main className="grid items-start gap-6 lg:grid-cols-[minmax(0,5fr)_minmax(0,7fr)]">
        <BuyPanel draft={draft} onDraft={setDraft} />
        <div className="flex min-w-0 flex-col gap-6">
          <PositionsPanel />
          <PnlChart draft={draft} />
        </div>
      </main>
    </>
  )
}

function NotConfigured() {
  return (
    <Notice tone="blue">
      No factory configured for {TARGET_CHAIN.name}.{' '}
      {TARGET_CHAIN_ID === 31337 && ANVIL_FORK === 'base' ? (
        <>
          Run <code>pnpm anvil:fork:base</code> and <code>pnpm dev:setup:base</code>, then restart <code>pnpm dev</code>
          .
        </>
      ) : TARGET_CHAIN_ID === 31337 ? (
        <>
          Run <code>pnpm anvil:fork</code> and <code>pnpm dev:setup</code>, then restart <code>pnpm dev</code>.
        </>
      ) : TARGET_CHAIN_ID === 8453 ? (
        <>
          The router needs a Panoptic V2 market on Base, which Panoptic has not launched yet. Once deployed with{' '}
          <code>script/base/DeployBase.s.sol</code>, run <code>pnpm frontend:env base</code> and restart{' '}
          <code>pnpm dev</code>.
        </>
      ) : TARGET_CHAIN_ID === 11155111 ? (
        <>
          Deploy with <code>pnpm deploy:sepolia</code>, run <code>pnpm frontend:env sepolia</code>, then restart{' '}
          <code>pnpm dev</code>.
        </>
      ) : (
        <>Set VITE_FACTORY_ADDRESS once the factory is deployed.</>
      )}
    </Notice>
  )
}
