// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Sepolia addresses for the router's test deployment.
/// @dev Panoptic has no usable v3 market on Sepolia, so `script/sepolia/DeployPanopticSepolia.s.sol` deploys Panoptic
///      V2 core and a market on the Uniswap v3 USDC/WETH 5 bps pool below. Test-token prices on this pool are
///      arbitrary (ETH traded near $47k when checked); only relative moves matter for testing.
library SepoliaAddresses {
    uint256 internal constant CHAIN_ID = 11_155_111;

    /// @dev Circle's test USDC (6 decimals) and the canonical Sepolia WETH9.
    address internal constant USDC = 0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238;
    address internal constant WETH = 0xfFf9976782d46CC05630D1f6eBAb18b2324d6B14;
    address internal constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;

    address internal constant V3_FACTORY = 0x0227628f3F023bb0B980b67D528571c95c6DaC1c;
    address internal constant V3_QUOTER_V2 = 0xEd1f6473345F45b75F8179591dd5bA1888cf2FB3;
    /// @dev USDC/WETH 5 bps: token0 = USDC, token1 = WETH, tickSpacing 10 (same orientation as mainnet).
    address internal constant V3_USDC_WETH_500 = 0x3289680dD4d6C10bb19b899729cda5eEF58AEfF1;
}
