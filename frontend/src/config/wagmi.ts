import { createConfig, http } from 'wagmi'
import { foundry, mainnet } from 'wagmi/chains'
import { injected, walletConnect } from 'wagmi/connectors'
import { TARGET_CHAIN_ID } from './contracts'

const walletConnectProjectId = import.meta.env.VITE_WALLETCONNECT_PROJECT_ID
// the target chain first, so wallets connect to it by default
const chains = TARGET_CHAIN_ID === 1 ? ([mainnet, foundry] as const) : ([foundry, mainnet] as const)

export const config = createConfig({
  chains,
  connectors: [injected(), ...(walletConnectProjectId ? [walletConnect({ projectId: walletConnectProjectId })] : [])],
  transports: {
    // An empty URL falls back to the chain's public RPC.
    [mainnet.id]: http(import.meta.env.VITE_MAINNET_RPC_URL || undefined),
    [foundry.id]: http(import.meta.env.VITE_ANVIL_RPC_URL || 'http://127.0.0.1:8545'),
  },
})

declare module 'wagmi' {
  interface Register {
    config: typeof config
  }
}
