// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {TokenId} from "panoptic/types/TokenId.sol";

import {IPanopticPool, ICollateralTracker} from "src/interfaces/IPanoptic.sol";
import {ISwapAdapter} from "src/interfaces/ISwapAdapter.sol";
import {IWETH} from "src/interfaces/IWETH.sol";
import {BucketLib} from "src/libraries/BucketLib.sol";

/// @notice Script helpers that give a router something to buy: acquire quote tokens and sell puts on the router's grid.
/// @dev Call between vm.startBroadcast/stopBroadcast; every call is sent from the broadcasting account.
library SeedLib {
    /// @notice Wrap `ethIn` ETH and sell it for USDC through `adapter`; USDC goes to `to`.
    function buyUsdc(IWETH weth, address usdc, ISwapAdapter adapter, uint256 ethIn, address to)
        internal
        returns (uint256 usdcOut)
    {
        weth.deposit{value: ethIn}();
        IERC20(address(weth)).approve(address(adapter), ethIn);
        usdcOut = adapter.swapExactIn(address(weth), usdc, ethIn, 0, to);
    }

    /// @notice Deposit `quoteAmount` as `seller`'s collateral (`seller` = the broadcasting account) and sell
    ///         `sizePerStrike` of puts (Panoptic asset = the router's asset, tokenType = quote) at the grid strikes the
    ///         router picks for `floors` at the current price; `sizePerStrike` 0 spends ~80% of the collateral. Skips
    ///         strikes whose range contains the price. The seller must hold no other positions in this pool.
    /// @return strikes the strikes sold (zero-padded)
    function sellGridPuts(
        IPanopticPool pp,
        ICollateralTracker ctQuote,
        address seller,
        uint256 quoteAmount,
        int24 grid,
        int24 width,
        uint16[] memory floors,
        uint128 sizePerStrike,
        bool assetIsToken0
    ) internal returns (int24[] memory strikes) {
        IERC20(ctQuote.asset()).approve(address(ctQuote), quoteAmount);
        ctQuote.deposit(quoteAmount, seller);

        int24 tick = pp.getCurrentTick();
        int24 half = BucketLib.halfRange(width, pp.tickSpacing());
        TokenId[] memory held = new TokenId[](floors.length);
        strikes = new int24[](floors.length);
        uint256 n;
        for (uint256 i; i < floors.length; i++) {
            int24 strike = BucketLib.snap(tick + BucketLib.tickOffsetForBps(floors[i], assetIsToken0), grid);
            if (!BucketLib.isOutOfTheMoney(strike, half, tick, assetIsToken0)) continue;
            uint256 assetIdx = assetIsToken0 ? 0 : 1;
            TokenId t = TokenId.wrap(uint256(pp.poolId())).addLeg(0, 1, assetIdx, 0, 1 - assetIdx, 0, strike, width);
            bool dup;
            for (uint256 j; j < n; j++) {
                if (TokenId.unwrap(held[j]) == TokenId.unwrap(t)) dup = true;
            }
            if (dup) continue;
            held[n] = t;
            strikes[n++] = strike;
            uint128 size = sizePerStrike;
            if (size == 0) {
                uint256 budget = (quoteAmount * 8) / 10 / floors.length;
                size = uint128(BucketLib.quoteToAsset(budget, strike, assetIsToken0));
            }

            TokenId[] memory ops = new TokenId[](1);
            ops[0] = t;
            TokenId[] memory fin = new TokenId[](n);
            for (uint256 j; j < n; j++) {
                fin[j] = held[j];
            }
            uint128[] memory sizes = new uint128[](1);
            sizes[0] = size;
            int24[3][] memory lim = new int24[3][](1);
            lim[0] = [int24(-887_272), int24(887_272), int24(8_388_607)];
            pp.dispatch(ops, fin, sizes, lim, false, 0);
        }
    }
}
