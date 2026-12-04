// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TokenId} from "panoptic/types/TokenId.sol";
import {BucketLib} from "src/libraries/BucketLib.sol";

contract BucketLibHarness {
    function snap(int24 tick, int24 grid) external pure returns (int24) {
        return BucketLib.snap(tick, grid);
    }
}

contract BucketLibTest is Test {
    BucketLibHarness h = new BucketLibHarness();

    function test_tickOffsetForBps() public pure {
        // log_1.0001(0.9) = -1053.6; TickMath rounds down to -1054
        assertEq(BucketLib.tickOffsetForBps(9000, true), -1054);
        assertEq(BucketLib.tickOffsetForBps(9000, false), 1054);
        assertEq(BucketLib.tickOffsetForBps(10_000, true), 0);
        assertEq(BucketLib.tickOffsetForBps(10_000, false), 0);
        assertEq(BucketLib.tickOffsetForBps(7500, false), 2877); // -log_1.0001(0.75) = 2876.9
    }

    function test_snap() public {
        assertEq(h.snap(1054, 250), 1000);
        assertEq(h.snap(1125, 250), 1250); // tie rounds up
        assertEq(h.snap(1124, 250), 1000);
        assertEq(h.snap(-1054, 250), -1000);
        assertEq(h.snap(-1126, 250), -1250);
        assertEq(h.snap(0, 250), 0);
        vm.expectRevert(BucketLib.InvalidGrid.selector);
        h.snap(1, 0);
    }

    function testFuzz_snap(int24 tick, uint16 g) public view {
        int24 grid = int24(uint24(bound(g, 1, 5000)));
        tick = int24(bound(tick, -800_000, 800_000));
        int24 s = h.snap(tick, grid);
        assertEq(s % grid, 0);
        int256 dist = int256(s) - int256(tick);
        assertLe(dist, int256(grid) / 2 + 1);
        assertGe(dist, -int256(grid) / 2 - 1);
    }

    function test_isOutOfTheMoney_ethToken1() public pure {
        // ETH token1: put chunk must lie entirely above the current tick
        assertTrue(BucketLib.isOutOfTheMoney(2000, 480, 1519, false));
        assertFalse(BucketLib.isOutOfTheMoney(2000, 480, 1520, false));
        assertFalse(BucketLib.isOutOfTheMoney(2000, 480, 2500, false));
        assertTrue(BucketLib.isBelowStrike(2000, 2001, false));
        assertFalse(BucketLib.isBelowStrike(2000, 1999, false));
    }

    function test_isOutOfTheMoney_ethToken0() public pure {
        assertTrue(BucketLib.isOutOfTheMoney(-2000, 480, -1519, true));
        assertFalse(BucketLib.isOutOfTheMoney(-2000, 480, -1520, true));
        assertTrue(BucketLib.isBelowStrike(-2000, -2001, true));
    }

    function test_putTokenId_ethToken1() public pure {
        uint64 poolId = 0x000a08e98f6c5ae1;
        TokenId t = BucketLib.putTokenId(poolId, 203_750, 96, 2, false);
        assertEq(t.poolId(), poolId);
        assertEq(t.countLegs(), 1);
        assertEq(t.asset(0), 1); // size in ETH (token1)
        assertEq(t.tokenType(0), 0); // USDC moves
        assertEq(t.isLong(0), 1);
        assertEq(t.optionRatio(0), 3); // leg index 2 -> ratio 3
        assertEq(t.riskPartner(0), 0);
        assertEq(t.strike(0), 203_750);
        assertEq(t.width(0), 96);
        t.validate();
    }

    function test_putTokenId_ethToken0() public pure {
        TokenId t = BucketLib.putTokenId(1, -203_750, 96, 0, true);
        assertEq(t.asset(0), 0);
        assertEq(t.tokenType(0), 1);
        assertEq(t.optionRatio(0), 1);
    }

    function test_conversions() public pure {
        // tick 202_658 on USDC/WETH ≈ 1,585 USDC per ETH
        uint256 usdc = BucketLib.assetToQuote(1 ether, 202_658, false);
        assertApproxEqRel(usdc, 1585e6, 0.01e18);
        uint256 eth = BucketLib.quoteToAsset(usdc, 202_658, false);
        assertApproxEqRel(eth, 1 ether, 1e12);
    }

    function test_intrinsicUsdc() public pure {
        // strike 1,054 ticks above spot (≈ 90% of price): no intrinsic value
        assertEq(BucketLib.intrinsicQuote(10 ether, 203_712, 202_658, false), 0);
        // spot crashed 1,054 ticks below the strike: ≈ 10% of 10 ETH at the strike price
        uint256 v = BucketLib.intrinsicQuote(10 ether, 202_658, 203_712, false);
        uint256 atStrike = BucketLib.assetToQuote(10 ether, 202_658, false);
        assertApproxEqRel(v, atStrike / 10, 0.01e18);
    }
}
