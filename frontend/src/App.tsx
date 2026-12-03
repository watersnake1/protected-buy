import { BuyPanel } from './components/BuyPanel'
import { ConnectButton } from './components/ConnectButton'
import { MarketStrip } from './components/MarketStrip'
import { PositionsPanel } from './components/PositionsPanel'
import { Notice } from './components/ui'
import { ROUTER, TARGET_CHAIN_ID } from './config/contracts'

export default function App() {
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
          No router configured for {TARGET_CHAIN_ID === 1 ? 'Ethereum' : 'the anvil fork'}. For local development run{' '}
          <code>pnpm anvil:fork</code> and <code>pnpm dev:setup</code>, then restart <code>pnpm dev</code>.
        </Notice>
      )}

      <MarketStrip />

      <main className="grid items-start gap-6 lg:grid-cols-[minmax(0,5fr)_minmax(0,7fr)]">
        <BuyPanel />
        <PositionsPanel />
      </main>
    </div>
  )
}
