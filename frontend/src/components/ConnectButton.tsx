import { useConnection, useConnect, useConnectors, useDisconnect } from 'wagmi'

function shorten(address: string) {
  return `${address.slice(0, 6)}…${address.slice(-4)}`
}

export function ConnectButton() {
  const { address, chain, isConnected } = useConnection()
  const connectors = useConnectors()
  const { mutate: connect, isPending, error } = useConnect()
  const { mutate: disconnect } = useDisconnect()

  if (isConnected && address) {
    return (
      <div className="flex items-center gap-3 text-sm">
        <span className="rounded-full bg-neutral-200 px-3 py-1 dark:bg-neutral-800">
          {chain?.name ?? 'Unknown chain'}
        </span>
        <span className="font-mono">{shorten(address)}</span>
        <button className="rounded-md border px-3 py-1" onClick={() => disconnect()}>
          Disconnect
        </button>
      </div>
    )
  }

  return (
    <div className="flex items-center gap-2 text-sm">
      {connectors.map((connector) => (
        <button
          key={connector.uid}
          className="rounded-md bg-neutral-900 px-3 py-1 text-white disabled:opacity-50 dark:bg-white dark:text-neutral-900"
          disabled={isPending}
          onClick={() => connect({ connector })}
        >
          {connector.name}
        </button>
      ))}
      {error && <span className="text-red-600">{error.message}</span>}
    </div>
  )
}
