import { ConnectButton } from './components/ConnectButton'
import { PoolPrice } from './components/PoolPrice'
import { routerAddress } from './config/addresses'

export default function App() {
  return (
    <div className="mx-auto flex min-h-screen max-w-3xl flex-col gap-8 p-6">
      <header className="flex items-center justify-between">
        <h1 className="text-xl font-semibold">Protected Buy</h1>
        <ConnectButton />
      </header>

      <main className="flex flex-col gap-6">
        <section className="rounded-xl border p-6">
          <PoolPrice />
        </section>

        <section className="rounded-xl border p-6 text-sm text-neutral-500">
          {routerAddress
            ? `Router: ${routerAddress}`
            : 'Router not deployed yet. Set VITE_ROUTER_ADDRESS in .env.local once it is.'}
        </section>
      </main>
    </div>
  )
}
