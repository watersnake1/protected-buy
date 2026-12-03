import { useEffect, useRef, useState } from 'react'
import { useConnect, useConnection, useConnectors, useDisconnect, useSwitchChain, type Connector } from 'wagmi'
import { TARGET_CHAIN_ID } from '../config/contracts'
import { Button } from './ui'

function shorten(address: string) {
  return `${address.slice(0, 6)}…${address.slice(-4)}`
}

/**
 * Wallets to offer. Installed extensions announce themselves (EIP-6963) as named connectors (Rabby, MetaMask, …);
 * the generic `injected` connector only duplicates whichever of them owns `window.ethereum`, so it is kept only
 * when no wallet announced itself.
 */
function useWalletOptions(): readonly Connector[] {
  const connectors = useConnectors()
  const announced = connectors.some((c) => c.type === 'injected' && c.id !== 'injected')
  return connectors.filter((c) => !(announced && c.id === 'injected'))
}

export function ConnectButton() {
  const { address, chainId, isConnected } = useConnection()
  const wallets = useWalletOptions()
  const { mutate: connect, isPending, error } = useConnect()
  const { mutate: disconnect } = useDisconnect()
  const { mutate: switchChain, isPending: switching } = useSwitchChain()
  const [open, setOpen] = useState(false)
  const menuRef = useRef<HTMLDivElement>(null)

  // close the wallet menu on an outside click or Escape
  useEffect(() => {
    if (!open) return
    const onClick = (e: MouseEvent) => {
      if (!menuRef.current?.contains(e.target as Node)) setOpen(false)
    }
    const onKey = (e: KeyboardEvent) => e.key === 'Escape' && setOpen(false)
    document.addEventListener('mousedown', onClick)
    document.addEventListener('keydown', onKey)
    return () => {
      document.removeEventListener('mousedown', onClick)
      document.removeEventListener('keydown', onKey)
    }
  }, [open])

  if (isConnected && address) {
    return (
      <div className="flex items-center gap-2 text-sm">
        {chainId !== TARGET_CHAIN_ID && (
          <Button variant="danger" disabled={switching} onClick={() => switchChain({ chainId: TARGET_CHAIN_ID })}>
            Switch to {TARGET_CHAIN_ID === 1 ? 'Ethereum' : 'Anvil fork'}
          </Button>
        )}
        <span className="rounded-lg border border-neutral-300 px-3 py-2 font-mono dark:border-neutral-700">
          {shorten(address)}
        </span>
        <Button variant="secondary" onClick={() => disconnect()}>
          Disconnect
        </Button>
      </div>
    )
  }

  const choose = (connector: Connector) => {
    setOpen(false)
    connect({ connector, chainId: TARGET_CHAIN_ID })
  }

  return (
    <div ref={menuRef} className="relative text-sm">
      <Button
        disabled={isPending || wallets.length === 0}
        aria-haspopup={wallets.length > 1 ? 'menu' : undefined}
        aria-expanded={wallets.length > 1 ? open : undefined}
        onClick={() => (wallets.length === 1 ? choose(wallets[0]) : setOpen((o) => !o))}
      >
        {isPending ? 'Connecting…' : 'Connect wallet'}
      </Button>

      {open && (
        <div
          role="menu"
          className="absolute right-0 z-10 mt-2 w-56 rounded-xl border border-neutral-200 bg-white p-1 shadow-lg dark:border-neutral-800 dark:bg-neutral-900"
        >
          {wallets.map((connector) => (
            <button
              key={connector.uid}
              role="menuitem"
              type="button"
              onClick={() => choose(connector)}
              className="flex w-full items-center gap-3 rounded-lg px-3 py-2 text-left hover:bg-neutral-100 dark:hover:bg-neutral-800"
            >
              {connector.icon ? (
                <img src={connector.icon} alt="" className="h-5 w-5 rounded" />
              ) : (
                <span className="h-5 w-5 rounded bg-neutral-200 dark:bg-neutral-700" />
              )}
              {connector.id === 'injected' ? 'Browser wallet' : connector.name}
            </button>
          ))}
        </div>
      )}

      {wallets.length === 0 && <p className="mt-1 text-xs text-neutral-500">No wallet found in this browser.</p>}
      {error && <p className="absolute right-0 mt-1 w-64 text-right text-xs text-red-600">{error.message}</p>}
    </div>
  )
}
