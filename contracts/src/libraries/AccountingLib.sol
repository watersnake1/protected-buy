// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

/// @title AccountingLib
/// @notice Signed per-notional accumulator math.
/// @dev Bucket accumulators hold CollateralTracker shares per unit of ETH notional, scaled by 1e18. A position's claim
///      on a bucket is `notional * (acc - snapshot) / 1e18`.
library AccountingLib {
    uint256 internal constant SCALE = 1e18;

    /// @notice `amount * SCALE / notional`, rounded toward zero.
    function perNotional(int256 amount, uint256 notional) internal pure returns (int256) {
        if (notional == 0 || amount == 0) return 0;
        uint256 v = Math.mulDiv(_abs(amount), SCALE, notional);
        return amount < 0 ? -SafeCast.toInt256(v) : SafeCast.toInt256(v);
    }

    /// @notice A position's share of an accumulator delta: `notional * delta / SCALE`.
    /// @dev Rounds positive results down and negative results away from zero, so rounding never favours the user.
    function claimOf(uint256 notional, int256 delta) internal pure returns (int256) {
        if (notional == 0 || delta == 0) return 0;
        if (delta > 0) return SafeCast.toInt256(Math.mulDiv(notional, uint256(delta), SCALE));
        return -SafeCast.toInt256(Math.mulDiv(notional, _abs(delta), SCALE, Math.Rounding.Ceil));
    }

    /// @notice `value * num / den` for a signed value, rounded toward zero.
    function scale(int256 value, uint256 num, uint256 den) internal pure returns (int256) {
        if (value == 0 || num == 0) return 0;
        uint256 v = Math.mulDiv(_abs(value), num, den);
        return value < 0 ? -SafeCast.toInt256(v) : SafeCast.toInt256(v);
    }

    function _abs(int256 x) private pure returns (uint256) {
        return x >= 0 ? uint256(x) : uint256(-x);
    }
}
