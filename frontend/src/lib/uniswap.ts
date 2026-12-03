import { encodeAbiParameters, keccak256, parseAbi, type Hex } from 'viem'
import type { PoolKey } from '../config/addresses'

/** PoolId = keccak256(abi.encode(PoolKey)), as in v4-core's PoolIdLibrary. */
export function poolId(key: PoolKey): Hex {
  return keccak256(
    encodeAbiParameters(
      [{ type: 'address' }, { type: 'address' }, { type: 'uint24' }, { type: 'int24' }, { type: 'address' }],
      [key.currency0, key.currency1, key.fee, key.tickSpacing, key.hooks],
    ),
  )
}

/**
 * Price of currency0 in units of currency1, adjusted for decimals.
 * For ETH/USDC: USDC per ETH.
 */
export function sqrtPriceX96ToPrice(sqrtPriceX96: bigint, decimals0: number, decimals1: number): number {
  const Q96 = 2n ** 96n
  // Scale before dividing to keep precision in bigint math.
  const scaled = (sqrtPriceX96 * sqrtPriceX96 * 10n ** 18n) / (Q96 * Q96)
  return (Number(scaled) / 1e18) * 10 ** (decimals0 - decimals1)
}

export const stateViewAbi = parseAbi([
  'function getSlot0(bytes32 poolId) view returns (uint160 sqrtPriceX96, int24 tick, uint24 protocolFee, uint24 lpFee)',
  'function getLiquidity(bytes32 poolId) view returns (uint128 liquidity)',
])
