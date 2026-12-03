import { useConnect, useConnection, useConnectors, useDisconnect, useSwitchChain } from 'wagmi'
import { TARGET_CHAIN_ID } from '../config/contracts'
import { Button } from './ui'

function shorten(address: string) {
  return `${address.slice(0, 6)}…${address.slice(-4)}`
}

export function ConnectButton() {
  const { address, chainId, isConnected } = useConnection()
  const connectors = useConnectors()
  const { mutate: connect, isPending, error } = useConnect()
  const { mutate: disconnect } = useDisconnect()
  const { mutate: switchChain, isPending: switching } = useSwitchChain()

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

  return (
    <div className="flex items-center gap-2 text-sm">
      {connectors.map((connector) => (
        <Button
          key={connector.uid}
          disabled={isPending}
          onClick={() => connect({ connector, chainId: TARGET_CHAIN_ID })}
        >
          {connector.name === 'Injected' ? 'Connect wallet' : connector.name}
        </Button>
      ))}
      {error && <span className="text-red-600">{error.message}</span>}
    </div>
  )
}
