// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Spot swap module used by the router. Replaceable through the timelock.
interface ISwapAdapter {
    error UnsupportedPair();
    error SlippageExceeded();
    error PartialFill();

    /// @notice Swap exactly `amountIn` of `tokenIn` (pulled from msg.sender) for `tokenOut`, sent to `recipient`.
    function swapExactIn(address tokenIn, address tokenOut, uint256 amountIn, uint256 minOut, address recipient)
        external
        returns (uint256 amountOut);
}
