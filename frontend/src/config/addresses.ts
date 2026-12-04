import type { Address } from 'viem'

/**
 * Per-network addresses the app needs before it knows a market: WETH (native ETH stands in for it) and Uniswap's v3
 * QuoterV2. Mirrors contracts/src/libraries/MainnetAddresses.sol and SepoliaAddresses.sol.
 *
 * Markets are not listed here: the app reads them from the factory (VITE_FACTORY_ADDRESS), and each market's tokens,
 * pool and Panoptic contracts from its router (see src/config/market.tsx), so new markets need no code changes.
 */
export type ChainAddresses = {
  weth: Address
  quoterV2: Address
}

const ethereum: ChainAddresses = {
  weth: '0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2',
  quoterV2: '0x61fFE014bA17989E743c5F6cB21bF9697530B21e',
}

const sepolia: ChainAddresses = {
  weth: '0xfFf9976782d46CC05630D1f6eBAb18b2324d6B14',
  quoterV2: '0xEd1f6473345F45b75F8179591dd5bA1888cf2FB3',
}

export const SUPPORTED_CHAINS = {
  1: { name: 'Ethereum', addresses: ethereum },
  11155111: { name: 'Sepolia', addresses: sepolia },
  // local anvil fork of mainnet (`pnpm anvil:fork`)
  31337: { name: 'Anvil fork', addresses: ethereum },
} as const satisfies Record<number, { name: string; addresses: ChainAddresses }>

export type SupportedChainId = keyof typeof SUPPORTED_CHAINS
