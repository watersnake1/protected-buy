import { createConfig, http } from 'wagmi'
import { base, foundry, mainnet, sepolia } from 'wagmi/chains'
import { injected, walletConnect } from 'wagmi/connectors'
import { TARGET_CHAIN_ID } from './contracts'

const walletConnectProjectId = import.meta.env.VITE_WALLETCONNECT_PROJECT_ID
const all = [mainnet, sepolia, base, foundry] as const
// the target chain first, so wallets connect to it by default
const target = all.find((c) => c.id === TARGET_CHAIN_ID)!
const chains = [target, ...all.filter((c) => c.id !== TARGET_CHAIN_ID)] as unknown as typeof all

export const config = createConfig({
  chains,
  connectors: [injected(), ...(walletConnectProjectId ? [walletConnect({ projectId: walletConnectProjectId })] : [])],
  transports: {
    // An empty URL falls back to the chain's public RPC.
    [mainnet.id]: http(import.meta.env.VITE_MAINNET_RPC_URL || undefined),
    [sepolia.id]: http(import.meta.env.VITE_SEPOLIA_RPC_URL || undefined),
    [base.id]: http(import.meta.env.VITE_BASE_RPC_URL || undefined),
    [foundry.id]: http(import.meta.env.VITE_ANVIL_RPC_URL || 'http://127.0.0.1:8545'),
  },
})

declare module 'wagmi' {
  interface Register {
    config: typeof config
  }
}
