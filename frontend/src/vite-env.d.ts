/// <reference types="vite/client" />

interface ImportMetaEnv {
  /** 1 (Ethereum), 11155111 (Sepolia) or 31337 (anvil mainnet fork) */
  readonly VITE_CHAIN_ID?: string
  /** Factory listing the markets */
  readonly VITE_FACTORY_ADDRESS?: string
  /** A single router, when there is no factory */
  readonly VITE_ROUTER_ADDRESS?: string
  readonly VITE_MAINNET_RPC_URL?: string
  readonly VITE_SEPOLIA_RPC_URL?: string
  readonly VITE_ANVIL_RPC_URL?: string
  readonly VITE_WALLETCONNECT_PROJECT_ID?: string
}

interface ImportMeta {
  readonly env: ImportMetaEnv
}
