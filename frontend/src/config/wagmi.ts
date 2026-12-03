import { createConfig, http } from 'wagmi'
import { foundry, mainnet, sepolia } from 'wagmi/chains'
import { injected, walletConnect } from 'wagmi/connectors'

const walletConnectProjectId = import.meta.env.VITE_WALLETCONNECT_PROJECT_ID

export const config = createConfig({
  chains: [mainnet, sepolia, foundry],
  connectors: [injected(), ...(walletConnectProjectId ? [walletConnect({ projectId: walletConnectProjectId })] : [])],
  transports: {
    // An empty URL falls back to the chain's public RPC.
    [mainnet.id]: http(import.meta.env.VITE_MAINNET_RPC_URL || undefined),
    [sepolia.id]: http(import.meta.env.VITE_SEPOLIA_RPC_URL || undefined),
    [foundry.id]: http(import.meta.env.VITE_ANVIL_RPC_URL || 'http://127.0.0.1:8545'),
  },
})

declare module 'wagmi' {
  interface Register {
    config: typeof config
  }
}
