/// <reference types="vite/client" />

interface ImportMetaEnv {
  /** 1 (Ethereum), 11155111 (Sepolia), 8453 (Base) or 31337 (local anvil fork, see VITE_ANVIL_FORK) */
  readonly VITE_CHAIN_ID?: string
  /** Factory listing the markets */
  readonly VITE_FACTORY_ADDRESS?: string
  /** A single router, when there is no factory */
  readonly VITE_ROUTER_ADDRESS?: string
  readonly VITE_MAINNET_RPC_URL?: string
  readonly VITE_SEPOLIA_RPC_URL?: string
  readonly VITE_BASE_RPC_URL?: string
  /** What the 31337 anvil fork copies: `mainnet` (default) or `base` */
  readonly VITE_ANVIL_FORK?: string
  readonly VITE_ANVIL_RPC_URL?: string
  readonly VITE_WALLETCONNECT_PROJECT_ID?: string
}

interface ImportMeta {
  readonly env: ImportMetaEnv
}
