import { parseAbi, type Address } from 'viem'
import { iProtectedBuyRouterAbi } from '../generated/contracts'
import { SUPPORTED_CHAINS, type SupportedChainId } from './addresses'

/**
 * Chain the app reads from and transacts on: 1 (Ethereum), 11155111 (Sepolia) or 31337 (anvil mainnet fork, see
 * `pnpm dev:setup`). An anvil fork of Sepolia keeps chain id 11155111: point VITE_SEPOLIA_RPC_URL at it.
 */
const configuredChainId = Number(import.meta.env.VITE_CHAIN_ID) || 1
if (!(configuredChainId in SUPPORTED_CHAINS)) {
  throw new Error(`VITE_CHAIN_ID ${configuredChainId} is not supported (use 1, 11155111 or 31337)`)
}
export const TARGET_CHAIN_ID = configuredChainId as SupportedChainId
export const TARGET_CHAIN = SUPPORTED_CHAINS[TARGET_CHAIN_ID]

export const ROUTER = (import.meta.env.VITE_ROUTER_ADDRESS || undefined) as Address | undefined

/** Uniswap v3 USDC/WETH 5 bps: USDC is token0, so a LOWER ETH price is a HIGHER tick. */
export const POOL_FEE = 500
export const TICK_SPACING = 10
export const MAX_TICK = 887_272
export const MAX_SPREAD_LIMIT = 8_388_607

/** Router ABI plus the Panoptic errors its calls can surface, so reverts decode to names. */
export const routerAbi = [
  ...iProtectedBuyRouterAbi,
  ...parseAbi([
    'error NotEnoughTokens(address tokenAddress, uint256 assetsRequested, uint256 assetBalance)',
    'error AccountInsolvent(uint256 solvent, uint256 numberOfTicks)',
    'error EffectiveLiquidityAboveThreshold()',
    'error NetLiquidityZero()',
    'error StaleOracle()',
    'error PriceBoundFail(int24 currentTick)',
    'error PriceImpactTooLarge()',
    'error ExceedsMaximumRedemption()',
    'error TooManyLegsOpen()',
  ]),
] as const

export const v3PoolAbi = parseAbi([
  'function slot0() view returns (uint160 sqrtPriceX96, int24 tick, uint16 observationIndex, uint16 observationCardinality, uint16 observationCardinalityNext, uint8 feeProtocol, bool unlocked)',
])

/** QuoterV2 functions are nonpayable but are meant to be called with eth_call; typed as view here. */
export const quoterAbi = parseAbi([
  'struct QuoteExactInputSingleParams { address tokenIn; address tokenOut; uint256 amountIn; uint24 fee; uint160 sqrtPriceLimitX96; }',
  'function quoteExactInputSingle(QuoteExactInputSingleParams params) view returns (uint256 amountOut, uint160 sqrtPriceX96After, uint32 initializedTicksCrossed, uint256 gasEstimate)',
])

export const panopticPoolAbi = parseAbi([
  'function SFPM() view returns (address)',
  'function getTWAP() view returns (int24)',
  'function getCurrentTick() view returns (int24)',
  'function isSafeMode() view returns (uint8)',
])

export const sfpmAbi = parseAbi([
  'function getAccountLiquidity(bytes poolKey, address owner, uint256 tokenType, int24 tickLower, int24 tickUpper) view returns (uint256)',
])

export const collateralTrackerAbi = parseAbi(['function convertToAssets(uint256 shares) view returns (uint256)'])
