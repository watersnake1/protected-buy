// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TokenId} from "panoptic/types/TokenId.sol";
import {LeftRightUnsigned, LeftRightSigned} from "panoptic/types/LeftRight.sol";
import {PositionBalance} from "panoptic/types/PositionBalance.sol";
import {RiskParameters} from "panoptic/types/RiskParameters.sol";

/// @notice The subset of Panoptic V2's CollateralTrackerV2 the router uses (ABI-compatible).
/// @dev Declared here so the router does not compile Panoptic's contracts, which do not build under via-IR.
interface ICollateralTracker {
    function asset() external view returns (address);
    function balanceOf(address account) external view returns (uint256);
    function assetsOf(address owner) external view returns (uint256);
    function convertToShares(uint256 assets) external view returns (uint256);
    function convertToAssets(uint256 shares) external view returns (uint256);
    function deposit(uint256 assets, address receiver) external payable returns (uint256 shares);
    function withdraw(
        uint256 assets,
        address receiver,
        address owner,
        TokenId[] calldata positionIdList,
        bool usePremiaAsCollateral
    ) external returns (uint256 shares);
}

/// @notice The subset of Panoptic V2's SemiFungiblePositionManager the router uses.
interface ISFPM {
    function getAccountPremium(
        bytes calldata poolKey,
        address owner,
        uint256 tokenType,
        int24 tickLower,
        int24 tickUpper,
        int24 atTick,
        uint256 isLong,
        uint256 vegoid
    ) external view returns (uint128 premium0, uint128 premium1);
}

/// @notice The subset of Panoptic V2's PanopticPoolV2 the router uses (ABI-compatible).
interface IPanopticPool {
    function SFPM() external view returns (ISFPM);
    function collateralToken0() external view returns (ICollateralTracker);
    function collateralToken1() external view returns (ICollateralTracker);
    function poolId() external view returns (uint64);
    function tickSpacing() external view returns (int24);
    function poolKey() external view returns (bytes memory);
    function getCurrentTick() external view returns (int24);
    function getTWAP() external view returns (int24);
    function numberOfLegs(address user) external view returns (uint256);
    function getRiskParameters(uint256 builderCode) external view returns (RiskParameters, int24);
    function pokeOracle() external;

    function dispatch(
        TokenId[] calldata positionIdList,
        TokenId[] calldata finalPositionIdList,
        uint128[] calldata positionSizes,
        int24[3][] calldata tickAndSpreadLimits,
        bool usePremiaAsCollateral,
        uint256 builderCode
    ) external;

    function getFullPositionsData(address user, bool includePendingPremium, TokenId[] calldata positionIdList)
        external
        view
        returns (
            LeftRightUnsigned shortPremium,
            LeftRightUnsigned longPremium,
            PositionBalance[] memory positionBalances,
            LeftRightUnsigned[] memory collateralRequirements,
            LeftRightSigned[] memory netPremiaPerPosition
        );
}
