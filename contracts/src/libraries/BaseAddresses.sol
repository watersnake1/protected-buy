// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Base mainnet (chain 8453) addresses the router depends on.
/// @dev Panoptic V2 is not deployed on Base (as of December 2026 its factories, SFPMs and pool implementation have no
///      code at their Ethereum addresses there). `script/base/DeployBase.s.sol` therefore takes the Panoptic market
///      as `PANOPTIC_POOL` and checks it is a market on `V3_WETH_USDC_500`.
library BaseAddresses {
    uint256 internal constant CHAIN_ID = 8453;

    /// @dev Native USDC (Circle, 6 decimals) and the OP Stack WETH9 predeploy.
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;

    address internal constant V3_FACTORY = 0x33128a8fC17869897dcE68Ed026d694621f6FDfD;
    /// @dev WETH/USDC 5 bps: token0 = WETH, token1 = USDC, tickSpacing 10. The reverse of mainnet: a lower ETH price
    ///      is a lower tick, and the router's WETH market has its asset as token0.
    address internal constant V3_WETH_USDC_500 = 0xd0b53D9277642d899DF5C87A3966A349A798F224;

    /// @dev OP Stack predeploy: L1 data fee of a transaction (`getL1Fee`), used for cost estimates.
    address internal constant GAS_PRICE_ORACLE = 0x420000000000000000000000000000000000000F;
}
