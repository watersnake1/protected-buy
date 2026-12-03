// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IUniswapV3Pool} from "univ3-core/interfaces/IUniswapV3Pool.sol";
import {ISwapAdapter} from "../interfaces/ISwapAdapter.sol";

/// @title SwapAdapterV3Direct
/// @notice Exact-input swaps directly against one Uniswap v3 pool (the pool the Panoptic market lives on).
contract SwapAdapterV3Direct is ISwapAdapter {
    using SafeERC20 for IERC20;

    error UnauthorizedCallback();

    uint160 internal constant MIN_SQRT_RATIO_PLUS_ONE = 4_295_128_740;
    uint160 internal constant MAX_SQRT_RATIO_MINUS_ONE =
        1_461_446_703_485_210_103_287_273_052_203_988_822_378_723_970_341;

    IUniswapV3Pool public immutable POOL;
    address public immutable TOKEN0;
    address public immutable TOKEN1;

    constructor(IUniswapV3Pool pool) {
        POOL = pool;
        TOKEN0 = pool.token0();
        TOKEN1 = pool.token1();
    }

    /// @inheritdoc ISwapAdapter
    function swapExactIn(address tokenIn, address tokenOut, uint256 amountIn, uint256 minOut, address recipient)
        external
        returns (uint256 amountOut)
    {
        bool zeroForOne;
        if (tokenIn == TOKEN0 && tokenOut == TOKEN1) zeroForOne = true;
        else if (!(tokenIn == TOKEN1 && tokenOut == TOKEN0)) revert UnsupportedPair();

        IERC20(tokenIn).safeTransferFrom(msg.sender, address(this), amountIn);

        (int256 amount0, int256 amount1) = POOL.swap(
            recipient,
            zeroForOne,
            int256(amountIn),
            zeroForOne ? MIN_SQRT_RATIO_PLUS_ONE : MAX_SQRT_RATIO_MINUS_ONE,
            abi.encode(tokenIn)
        );

        (int256 paid, int256 received) = zeroForOne ? (amount0, amount1) : (amount1, amount0);
        if (uint256(paid) != amountIn) revert PartialFill();
        amountOut = uint256(-received);
        if (amountOut < minOut) revert SlippageExceeded();
    }

    /// @notice Uniswap v3 swap callback: pay the pool what the swap owes.
    function uniswapV3SwapCallback(int256 amount0Delta, int256 amount1Delta, bytes calldata data) external {
        if (msg.sender != address(POOL)) revert UnauthorizedCallback();
        address tokenIn = abi.decode(data, (address));
        uint256 owed = uint256(amount0Delta > 0 ? amount0Delta : amount1Delta);
        IERC20(tokenIn).safeTransfer(msg.sender, owed);
    }
}
