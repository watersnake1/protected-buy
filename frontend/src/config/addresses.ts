import type { Address } from 'viem'

/** Mirrors contracts/src/libraries/MainnetAddresses.sol. The same addresses apply on an anvil mainnet fork. */
export const mainnet = {
  usdc: '0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48',
  weth: '0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2',
  permit2: '0x000000000022D473030F116dDEE9F6B43aC78BA3',
  // Uniswap v3 USDC/WETH 5 bps: the router's venue (token0 = USDC, token1 = WETH)
  v3UsdcWeth500: '0x88e6A0c2dDD26FEEb64F039a2c41296FcB3f5640',
  v3QuoterV2: '0x61fFE014bA17989E743c5F6cB21bF9697530B21e',
  // Panoptic V2 market on that pool
  panopticPool: '0x00000000000E98f6c5aE16835bAdF2f7cC0d49D7',
  panopticCtUsdc: '0x3E24E4Ab1e097F35C910eb9242a8C1530ee9C482',
  panopticCtWeth: '0xE1e01ac7E6b2671b82Aea4Db812a5c444523a039',
  panopticSfpmV3: '0x00000000000005E4693aDc8Ec0f12D686f728198',
} as const satisfies Record<string, Address>
