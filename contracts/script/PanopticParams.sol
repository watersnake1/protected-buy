// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {RiskEngineParameters} from "panoptic/types/RiskEngineParameters.sol";

/// @notice Risk parameters for test deployments of Panoptic V2. Kept apart from `PanopticDeployLib` so tests can use
///         them without importing Panoptic's contracts (which compile without via-IR, unlike the router).
library PanopticParams {
    /// @dev Mainnet's live blue-chip tier (lib/panoptic-v2-core/build-config-RiskEngine.json).
    function blueChipMainnet() internal pure returns (RiskEngineParameters memory) {
        return RiskEngineParameters({
            crossBuffer0: 9_000_000,
            crossBuffer1: 9_000_000,
            emaPeriods: uint96(60 + (120 << 24) + (240 << 48) + (960 << 72)),
            maxTicksDelta: 724,
            maxClampDelta: 149,
            maxTwapDeltaDispatch: 513,
            maxSpread: 90_000,
            bpDecreaseBuffer: 10_750_000,
            sellerCollateralRatio: 2_000_000,
            buyerCollateralRatio: 100_000,
            maintMarginRate: 1_000_000,
            loanMarginDivisor: 4,
            forceExerciseCost: 5_000_000,
            targetPoolUtil: 6_666_667,
            saturatedPoolUtil: 9_000_000,
            maxOpenLegs: 26,
            maxBonus: 2_000_000,
            notionalFee: 3,
            premiumFee: 750,
            protocolSplit: 5000,
            builderSplit: 4000,
            minRateAtTarget: 0.02 ether / int256(365 days)
        });
    }
}
