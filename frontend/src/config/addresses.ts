import type { Address } from 'viem'

/** Mirrors contracts/src/libraries/MainnetAddresses.sol. */
export const mainnet = {
  usdc: '0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48',
  weth: '0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2',
  permit2: '0x000000000022D473030F116dDEE9F6B43aC78BA3',
  // Uniswap v3 USDC/WETH 5 bps: the router's venue (token0 = USDC, token1 = WETH)
  v3UsdcWeth500: '0x88e6A0c2dDD26FEEb64F039a2c41296FcB3f5640',
  // Panoptic V2 market on that pool
  panopticPool: '0x00000000000E98f6c5aE16835bAdF2f7cC0d49D7',
  panopticCtUsdc: '0x3E24E4Ab1e097F35C910eb9242a8C1530ee9C482',
  panopticCtWeth: '0xE1e01ac7E6b2671b82Aea4Db812a5c444523a039',
  // Uniswap v4 (reference only)
  poolManager: '0x000000000004444c5dc75cB358380D2e3dE08A90',
  v4StateView: '0x7fFE42C4a5DEeA5b0feC41C94C136Cf115597227',
  v4Quoter: '0x52F0E24D1c21C8A0cB1e5a5dD6198556BD9E1203',
} as const satisfies Record<string, Address>

/** ETH/USDC 5 bps Uniswap v4 pool (native ETH = currency0, no hooks). Used for the reference price display. */
export const ethUsdcPoolKey = {
  currency0: '0x0000000000000000000000000000000000000000',
  currency1: mainnet.usdc,
  fee: 500,
  tickSpacing: 10,
  hooks: '0x0000000000000000000000000000000000000000',
} as const satisfies PoolKey

export type PoolKey = {
  currency0: Address
  currency1: Address
  fee: number
  tickSpacing: number
  hooks: Address
}

export const routerAddress = (import.meta.env.VITE_ROUTER_ADDRESS || undefined) as Address | undefined
