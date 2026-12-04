import type { Address } from 'viem'

/**
 * Per-network Uniswap venue and tokens. Mirrors contracts/src/libraries/MainnetAddresses.sol and
 * SepoliaAddresses.sol. Panoptic's market addresses are not listed here: the app reads them from the router
 * (see src/config/market.tsx), so any deployment works without code changes.
 */
export type Venue = {
  usdc: Address
  weth: Address
  /** Uniswap v3 USDC/WETH 5 bps pool the router swaps on (USDC = token0) */
  pool: Address
  quoterV2: Address
  /** Known Panoptic market, used for price display before a router is configured */
  panopticPool?: Address
}

const ethereum: Venue = {
  usdc: '0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48',
  weth: '0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2',
  pool: '0x88e6A0c2dDD26FEEb64F039a2c41296FcB3f5640',
  quoterV2: '0x61fFE014bA17989E743c5F6cB21bF9697530B21e',
  panopticPool: '0x00000000000E98f6c5aE16835bAdF2f7cC0d49D7',
}

const sepolia: Venue = {
  usdc: '0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238', // Circle test USDC
  weth: '0xfFf9976782d46CC05630D1f6eBAb18b2324d6B14',
  pool: '0x3289680dD4d6C10bb19b899729cda5eEF58AEfF1',
  quoterV2: '0xEd1f6473345F45b75F8179591dd5bA1888cf2FB3',
}

export const SUPPORTED_CHAINS = {
  1: { name: 'Ethereum', venue: ethereum },
  11155111: { name: 'Sepolia', venue: sepolia },
  // local anvil fork of mainnet (`pnpm anvil:fork`)
  31337: { name: 'Anvil fork', venue: ethereum },
} as const satisfies Record<number, { name: string; venue: Venue }>

export type SupportedChainId = keyof typeof SUPPORTED_CHAINS
