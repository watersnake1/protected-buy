// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";
import {TokenId} from "panoptic/types/TokenId.sol";
import {PanopticMath} from "panoptic/libraries/PanopticMath.sol";

/// @title BucketLib
/// @notice Strike grid, moneyness checks, put tokenId construction and ETH/USDC conversions.
/// @dev Pool ticks price token1 in token0. When ETH is token1 (the Uniswap v3 USDC/WETH pool), a LOWER ETH price is a
///      HIGHER tick. Every function takes `ethIsToken0` so the router works in either orientation.
library BucketLib {
    error InvalidGrid();

    /// @notice Number of option legs (tokenIds) per bucket: one main position plus three slots.
    uint256 internal constant LEGS_PER_BUCKET = 4;

    /// @notice Pool-tick offset that moves the ETH price by the factor `bps / 10_000`.
    /// @dev log_1.0001(bps / 10_000), signed for the pool orientation. `bps` must be in (0, 10_000].
    function tickOffsetForBps(uint256 bps, bool ethIsToken0) internal pure returns (int24) {
        // sqrt(bps / 10_000) in Q96: sqrt(bps * 2^192 / 10_000)
        uint160 sqrtX96 = uint160(Math.sqrt(Math.mulDiv(bps, 1 << 192, 10_000)));
        int24 t = TickMath.getTickAtSqrtPrice(sqrtX96); // <= 0 for bps <= 10_000
        // ETH token0: pool price = USDC per ETH, so ETH price * f => tick + log(f)
        // ETH token1: pool price = ETH per USDC, so ETH price * f => tick - log(f)
        return ethIsToken0 ? t : -t;
    }

    /// @notice Snap `tick` to the nearest multiple of `grid` (ties round up).
    function snap(int24 tick, int24 grid) internal pure returns (int24) {
        if (grid <= 0) revert InvalidGrid();
        int24 q = tick / grid;
        int24 r = tick % grid;
        if (r < 0) {
            q -= 1;
            r += grid;
        }
        if (r * 2 >= grid) q += 1;
        return q * grid;
    }

    /// @notice Half of the chunk's tick range. Width * tickSpacing must be even so the chunk is symmetric.
    function halfRange(int24 width, int24 tickSpacing) internal pure returns (int24) {
        return (width * tickSpacing) / 2;
    }

    /// @notice True when the whole chunk lies below the current ETH price (the put is fully out of the money).
    function isOutOfTheMoney(int24 strike, int24 half, int24 currentTick, bool ethIsToken0)
        internal
        pure
        returns (bool)
    {
        // ETH token1: high ETH price = low tick, so the chunk must be entirely above the current tick.
        return ethIsToken0 ? currentTick > strike + half : currentTick < strike - half;
    }

    /// @notice True when the ETH price at `tick` is below the strike (the put has intrinsic value).
    function isBelowStrike(int24 strike, int24 tick, bool ethIsToken0) internal pure returns (bool) {
        return ethIsToken0 ? tick < strike : tick > strike;
    }

    /// @notice Build the single-leg long ETH put held in leg `legIndex` of a bucket.
    /// @dev asset = ETH (positionSize is in ETH), tokenType = USDC (the token moved when the chunk is out of the
    /// money), optionRatio = legIndex + 1 so the four legs of a bucket are distinct tokenIds on the same chunk.
    function putTokenId(uint64 poolId, int24 strike, int24 width, uint256 legIndex, bool ethIsToken0)
        internal
        pure
        returns (TokenId)
    {
        uint256 ethIdx = ethIsToken0 ? 0 : 1;
        return TokenId.wrap(uint256(poolId)).addLeg(0, legIndex + 1, ethIdx, 1, 1 - ethIdx, 0, strike, width);
    }

    /// @notice Uniswap liquidity of a leg of `positionSize` contracts.
    function legLiquidity(TokenId tokenId, uint128 positionSize) internal pure returns (uint128) {
        if (positionSize == 0) return 0;
        return PanopticMath.getLiquidityChunk(tokenId, 0, positionSize).liquidity();
    }

    /// @notice Convert an ETH amount to USDC at `tick`.
    function ethToUsdc(uint256 eth, int24 tick, bool ethIsToken0) internal pure returns (uint256) {
        uint160 s = TickMath.getSqrtPriceAtTick(tick);
        return ethIsToken0 ? PanopticMath.convert0to1(eth, s) : PanopticMath.convert1to0(eth, s);
    }

    /// @notice Convert a USDC amount to ETH at `tick`.
    function usdcToEth(uint256 usdc, int24 tick, bool ethIsToken0) internal pure returns (uint256) {
        uint160 s = TickMath.getSqrtPriceAtTick(tick);
        return ethIsToken0 ? PanopticMath.convert1to0(usdc, s) : PanopticMath.convert0to1(usdc, s);
    }

    /// @notice Intrinsic value proxy of `notional` ETH of puts struck at `strike` with the price at `tick`, in USDC.
    /// @dev Used only to split a lump-sum payout between buckets, so a vanilla put payoff is precise enough.
    function intrinsicUsdc(uint256 notional, int24 strike, int24 tick, bool ethIsToken0)
        internal
        pure
        returns (uint256)
    {
        if (!isBelowStrike(strike, tick, ethIsToken0)) return 0;
        uint256 atStrike = ethToUsdc(notional, strike, ethIsToken0);
        uint256 atSpot = ethToUsdc(notional, tick, ethIsToken0);
        return atStrike > atSpot ? atStrike - atSpot : 0;
    }
}
