// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Ethereum mainnet addresses the router depends on.
/// @dev Panoptic infrastructure addresses come from `lib/panoptic-v2-core/build-config-v4.json`. There is no Panoptic
///      market on the Uniswap v4 ETH/USDC pool (checked against the v4 factory for every fee tier and risk engine);
///      the live ETH market is on the Uniswap v3 USDC/WETH 5 bps pool, which is what the router targets.
library MainnetAddresses {
    // ---------------------------------------------------------------- tokens
    address internal constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;

    // ---------------------------------------------------------------- Uniswap
    address internal constant POOL_MANAGER = 0x000000000004444c5dc75cB358380D2e3dE08A90;
    address internal constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address internal constant UNIVERSAL_ROUTER = 0x66a9893cC07D91D95644AEDD05D03f95e1dBA8Af;
    address internal constant V4_STATE_VIEW = 0x7fFE42C4a5DEeA5b0feC41C94C136Cf115597227;
    address internal constant V4_QUOTER = 0x52F0E24D1c21C8A0cB1e5a5dD6198556BD9E1203;

    /// @dev ETH/USDC 5 bps v4 pool: currency0 = native ETH (address(0)), currency1 = USDC.
    uint24 internal constant ETH_USDC_FEE = 500;
    int24 internal constant ETH_USDC_TICK_SPACING = 10;

    // ---------------------------------------------------------------- Uniswap v3 venue (router target)
    /// @dev USDC/WETH 5 bps: token0 = USDC, token1 = WETH, tickSpacing 10. A lower ETH price is a higher tick.
    address internal constant V3_USDC_WETH_500 = 0x88e6A0c2dDD26FEEb64F039a2c41296FcB3f5640;

    // ---------------------------------------------------------------- Panoptic V2 market on V3_USDC_WETH_500
    address internal constant PANOPTIC_POOL_USDC_WETH = 0x00000000000E98f6c5aE16835bAdF2f7cC0d49D7;
    address internal constant PANOPTIC_CT_USDC = 0x3E24E4Ab1e097F35C910eb9242a8C1530ee9C482;
    address internal constant PANOPTIC_CT_WETH = 0xE1e01ac7E6b2671b82Aea4Db812a5c444523a039;
    address internal constant PANOPTIC_SFPM_V3 = 0x00000000000005E4693aDc8Ec0f12D686f728198;

    // ---------------------------------------------------------------- Panoptic V2 infrastructure (Uniswap v4
    // deployment)
    address internal constant PANOPTIC_FACTORY_V4 = 0x0000000000000c51d0f8cf4bd9adE7191372a625;
    address internal constant PANOPTIC_SFPM_V4 = 0x00000000000005C3287f136Ef5AF56c68Ea6849f;
    address internal constant PANOPTIC_POOL_IMPL = 0x000000000000135429F0DaCaB61639Bf6a63EbbC;
    address internal constant PANOPTIC_COLLATERAL_TRACKER_IMPL = 0x0000000000001d9c38CA405A2e04420865A08A33;
    address internal constant PANOPTIC_RISK_ENGINE = 0x000000000000F0b287c19f606bC3A471F260c502;
    address internal constant PANOPTIC_RISK_ENGINE_PROXY = 0x000000000000ffE5eFdB5AE76b9200263C58b4c0;
    address internal constant PANOPTIC_GUARDIAN = 0x0000000000000D329aCC1514f4Ba05584a8369ed;
}
