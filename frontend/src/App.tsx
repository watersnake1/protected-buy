import { useState } from 'react'
import { BuyPanel } from './components/BuyPanel'
import { ConnectButton } from './components/ConnectButton'
import { MarketStrip } from './components/MarketStrip'
import { PnlChart } from './components/PnlChart'
import { PositionsPanel } from './components/PositionsPanel'
import { Notice } from './components/ui'
import { ROUTER, TARGET_CHAIN, TARGET_CHAIN_ID } from './config/contracts'
import { DEFAULT_DRAFT } from './hooks/useBuyQuote'

export default function App() {
  const [draft, setDraft] = useState(DEFAULT_DRAFT)
  return (
    <div className="mx-auto flex min-h-screen max-w-6xl flex-col gap-6 p-4 sm:p-6">
      <header className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h1 className="text-xl font-semibold">Protected Buy</h1>
          <p className="text-sm text-neutral-500">Buy ETH with USDC and a Panoptic put under it, in one transaction.</p>
        </div>
        <ConnectButton />
      </header>

      {!ROUTER && (
        <Notice tone="blue">
          No router configured for {TARGET_CHAIN.name}.{' '}
          {TARGET_CHAIN_ID === 31337 ? (
            <>
              Run <code>pnpm anvil:fork</code> and <code>pnpm dev:setup</code>, then restart <code>pnpm dev</code>.
            </>
          ) : TARGET_CHAIN_ID === 11155111 ? (
            <>
              Deploy with <code>pnpm deploy:sepolia</code>, run <code>pnpm frontend:env sepolia</code>, then restart{' '}
              <code>pnpm dev</code>.
            </>
          ) : (
            <>Set VITE_ROUTER_ADDRESS once the router is deployed.</>
          )}
        </Notice>
      )}

      <MarketStrip />

      <main className="grid items-start gap-6 lg:grid-cols-[minmax(0,5fr)_minmax(0,7fr)]">
        <BuyPanel draft={draft} onDraft={setDraft} />
        <div className="flex min-w-0 flex-col gap-6">
          <PositionsPanel />
          {ROUTER && <PnlChart draft={draft} />}
        </div>
      </main>
    </div>
  )
}
