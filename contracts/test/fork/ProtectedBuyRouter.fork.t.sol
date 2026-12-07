// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {console2} from "forge-std/Test.sol";
import {TokenId} from "panoptic/types/TokenId.sol";
import {IProtectedBuyRouterTypes as T, IProtectedBuyRouter} from "src/interfaces/IProtectedBuyRouter.sol";
import {RouterForkBase} from "./RouterForkBase.sol";

/// @notice End-to-end router flows against the live Panoptic V2 USDC/WETH market (spec §14 integration tests).
contract ProtectedBuyRouterForkTest is RouterForkBase {
    // ------------------------------------------------------------------ entry

    function test_fork_buy_opensPutAndSendsEth() public {
        int24 strike = _targetStrike(9000);
        _sellPuts(strike, 100 ether);

        uint256 ethBefore = alice.balance;
        uint256 id = _buy(alice, 20_000e6);

        T.PositionView memory p = router.getPosition(id);
        T.BucketView memory b = router.getBucket(p.bucketId);
        assertEq(p.owner, alice);
        assertEq(b.strike, strike, "strike on grid");
        assertEq(uint8(b.status), uint8(T.BucketStatus.ACTIVE));
        assertEq(b.slotMask, 1, "main leg");
        assertEq(b.legSize[0], p.notional, "leg covers notional");
        assertEq(b.totalNotional, p.notional);
        assertEq(PP.numberOfLegs(address(router)), 1);
        assertEq(router.positionList().length, 1);

        // the put covers ALL the ETH bought (including the ETH reserve); the user gets it minus the reserve
        uint256 received = alice.balance - ethBefore;
        assertApproxEqRel(received, (uint256(p.notional) * 9750) / 10_000, 0.001e18, "spot ETH = 97.5% of ETH out");
        assertGt(p.sharesQuote, 0);
        assertGt(p.sharesAsset, 0);
        console2.log("ETH out (notional)", p.notional);
        console2.log("health bps", router.accountHealthBps());
        (int256 eq, uint256 maint) = router.positionEquityAsset(id);
        console2.log("equity / maintenance (wei)", uint256(eq), maint);
        assertGt(eq, int256(maint));
        _assertAccounting(_ids(id));
    }

    function test_fork_buy_secondBuyersUseSlots_thenConsolidate() public {
        int24 strike = _targetStrike(9000);
        _sellPuts(strike, 200 ether);

        uint256 a = _buy(alice, 20_000e6);
        uint256 b2 = _buy(bob, 10_000e6);
        uint256 c = _buy(carol, 5000e6);
        T.BucketView memory b = router.getBucket(1);
        assertEq(b.slotMask, 0x07, "main + slots 1 and 2");
        assertEq(router.getPosition(b2).legIndex, 1);
        assertEq(router.getPosition(c).legIndex, 2);
        // slot leg i holds size * (i + 1) of notional
        assertEq(uint256(b.legSize[1]) * 2, router.getPosition(b2).notional);
        assertEq(uint256(b.legSize[2]) * 3, router.getPosition(c).notional);
        assertEq(PP.numberOfLegs(address(router)), 3);

        // a fourth buyer takes slot 3, then the bucket is busy
        uint256 d = _buy(alice, 5000e6);
        assertEq(router.getPosition(d).legIndex, 3);
        deal(address(USDC), bob, 1000e6);
        vm.startPrank(bob);
        USDC.approve(address(router), 1000e6);
        vm.expectRevert(T.BucketBusy.selector);
        router.protectedBuy(_buyParams(1000e6, 9000, 5000, T.RehedgeMode.TRAILING_PCT));
        vm.stopPrank();

        uint256 keeperBefore = WETH.balanceOf(keeper);
        vm.prank(keeper);
        router.consolidate(1);
        b = router.getBucket(1);
        assertEq(b.slotMask, 1, "merged into main");
        assertEq(b.legSize[0], b.totalNotional, "main covers everyone");
        assertEq(PP.numberOfLegs(address(router)), 1);
        assertGt(WETH.balanceOf(keeper), keeperBefore, "keeper bounty");

        uint256[] memory ids = new uint256[](4);
        (ids[0], ids[1], ids[2], ids[3]) = (a, b2, c, d);
        _assertAccounting(ids);

        // merged holders unwind from the main leg
        uint128 nb = router.getPosition(b2).notional;
        vm.prank(bob);
        router.unwind(_unwindParams(b2, nb, T.UnwindMode.RETURN_RESERVE));
        assertEq(router.getBucket(1).legSize[0], router.getBucket(1).totalNotional);
        ids[1] = 0;
        _assertAccounting(ids);
    }

    function test_fork_buy_partialCoverage() public {
        int24 strike = _targetStrike(9000);
        // buyers can only take liquidity sellers provided: ~12.4 ETH is needed, sell 4 so only the 25% rung fits
        _sellPuts(strike, 4 ether);
        uint256 ethBefore = alice.balance;
        uint256 id = _buy(alice, 20_000e6, 9000, 2500, T.RehedgeMode.TRAILING_PCT);
        T.PositionView memory p = router.getPosition(id);
        uint256 received = alice.balance - ethBefore;
        console2.log("covered notional / ETH received", p.notional, received);
        // the 25% rung: notional ≈ a quarter of the ETH bought; the user gets all ETH but the kept reserve
        assertApproxEqRel(uint256(p.notional) * 4, received, 0.01e18);
        assertGt(uint256(p.notional) * 4, received);
        _assertAccounting(_ids(id));
    }

    function test_fork_buy_revertsWithoutSellers() public {
        deal(address(USDC), alice, 20_000e6);
        vm.startPrank(alice);
        USDC.approve(address(router), 20_000e6);
        vm.expectRevert(T.InsufficientCoverage.selector);
        router.protectedBuy(_buyParams(20_000e6, 9000, 5000, T.RehedgeMode.TRAILING_PCT));
        vm.stopPrank();
    }

    function test_fork_buy_rejectsBadParams() public {
        deal(address(USDC), alice, 20_000e6);
        vm.startPrank(alice);
        USDC.approve(address(router), 20_000e6);
        T.BuyParams memory p = _buyParams(20_000e6, 9000, 5000, T.RehedgeMode.TRAILING_PCT);
        p.reserveBps = 100;
        vm.expectRevert(T.ReserveOutOfBounds.selector);
        router.protectedBuy(p);
        p.reserveBps = 500;
        p.floorBps = 7000;
        vm.expectRevert(T.FloorOutOfBounds.selector);
        router.protectedBuy(p);
        // a floor of 100% puts the current price inside the chunk
        p.floorBps = 10_000;
        vm.expectRevert(T.StrikeInRange.selector);
        router.protectedBuy(p);
        p.floorBps = 9000;
        p.deadline = vm.getBlockTimestamp() - 1;
        vm.expectRevert(T.StaleDeadline.selector);
        router.protectedBuy(p);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------ unwind

    function test_fork_unwind_returnReserve_chargesPremium() public {
        int24 strike = _targetStrike(9000);
        _sellPuts(strike, 100 ether);
        uint256 id = _buy(alice, 20_000e6);
        T.PositionView memory p0 = router.getPosition(id);

        // drift into the range and trade there: premium accrues
        _moveTickTo(strike - 200);
        _churn(5);
        _assertAccounting(_ids(id));
        T.PositionView memory p1 = router.getPosition(id);
        (int256 u1, int256 e1) = router.positionClaimShares(id);
        assertTrue(u1 < p0.sharesQuote || e1 < p0.sharesAsset, "premium charged");
        p1;

        uint256 ethBefore = alice.balance;
        uint256 usdcBefore = USDC.balanceOf(alice);
        vm.prank(alice);
        (uint256 ethOut, uint256 usdcOut) = router.unwind(_unwindParams(id, p0.notional, T.UnwindMode.RETURN_RESERVE));
        console2.log("unwind ETH / USDC", ethOut, usdcOut);
        assertEq(alice.balance - ethBefore, ethOut);
        assertEq(USDC.balanceOf(alice) - usdcBefore, usdcOut);
        assertEq(router.getPosition(id).notional, 0);
        assertEq(router.ownerOf(id), address(0), "receipt burned");
        assertEq(PP.numberOfLegs(address(router)), 0);
        assertEq(uint8(router.getBucket(1).status), uint8(T.BucketStatus.MIGRATED), "empty bucket retired");
        _assertAccounting(new uint256[](0));
    }

    function test_fork_unwind_partial() public {
        int24 strike = _targetStrike(9000);
        _sellPuts(strike, 100 ether);
        uint256 id = _buy(alice, 20_000e6);
        uint128 n = router.getPosition(id).notional;

        vm.prank(alice);
        router.unwind(_unwindParams(id, n / 2, T.UnwindMode.RETURN_RESERVE));
        T.PositionView memory p = router.getPosition(id);
        assertEq(p.notional, n - n / 2);
        assertEq(router.getBucket(1).legSize[0], p.notional);
        _assertAccounting(_ids(id));
    }

    function test_fork_unwind_sellAndClose_afterCrash_locksProtectedValue() public {
        int24 strike = _targetStrike(9000);
        _sellPuts(strike, 100 ether);
        uint256 id = _buy(alice, 20_000e6);
        uint128 n = router.getPosition(id).notional;
        T.BucketView memory b = router.getBucket(1);

        // ETH crashes ~10% below the bottom of the range
        _moveTickTo(b.strike + 480 + 1000);
        _assertAccounting(_ids(id));

        deal(alice, n);
        vm.prank(alice);
        (uint256 ethOut, uint256 usdcOut) = router.unwind{value: n}(_unwindParams(id, n, T.UnwindMode.SELL_AND_CLOSE));
        // protected value: the ETH notional at roughly the strike, minus fees and the range's rounded corner
        uint256 atStrike = _ethToUsdcAt(n, b.strike);
        console2.log("SELL_AND_CLOSE USDC / ETH back", usdcOut, ethOut);
        console2.log("notional at strike (USDC)", atStrike);
        uint256 total = usdcOut + _ethToUsdcAt(ethOut, _tick());
        assertGt(total, (atStrike * 90) / 100, "most of the strike value is locked in");
        _assertAccounting(new uint256[](0));
    }

    // ------------------------------------------------------------------ force exercise, reconcile, rehedge

    function test_fork_forceExercise_reconcile_rehedgeTrailing() public {
        int24 strike = _targetStrike(9000);
        _sellPuts(strike, 100 ether);
        uint256 id = _buy(alice, 20_000e6);
        uint128 n = router.getPosition(id).notional;
        // TRAILING_PCT re-hedges at the oracle tick plus the bucket's strike offset (strike - tick at creation)
        int24 floorOffset = router.getBucket(1).strike - _tick();

        // ETH crashes far below the range; a third party force-exercises the router's put
        _moveTickTo(strike + 480 + 1500);
        _settleOracle(200);
        address exercisor = makeAddr("pbr-exercisor");
        vm.etch(exercisor, "");
        deal(address(USDC), exercisor, 100_000e6);
        deal(address(WETH), exercisor, 100 ether);
        vm.startPrank(exercisor);
        USDC.approve(address(CT_QUOTE), type(uint256).max);
        WETH.approve(address(CT_ASSET), type(uint256).max);
        CT_QUOTE.deposit(100_000e6, exercisor);
        CT_ASSET.deposit(100 ether, exercisor);
        uint256[] memory raw = router.positionList();
        TokenId[] memory list = new TokenId[](raw.length);
        for (uint256 i; i < raw.length; i++) {
            list[i] = TokenId.wrap(raw[i]);
        }
        (bool ok, bytes memory err) = address(PP)
            .call(
                abi.encodeWithSignature(
                    "dispatchFrom(uint256[],address,uint256[],uint256[],uint256)",
                    new uint256[](0),
                    address(router),
                    raw,
                    new uint256[](0),
                    uint256(0)
                )
            );
        vm.stopPrank();
        if (!ok) {
            console2.logBytes(err);
            revert("force exercise failed");
        }
        assertEq(PP.numberOfLegs(address(router)), 0);

        // same-block reconcile by a keeper
        vm.prank(keeper);
        router.reconcile();
        T.BucketView memory b = router.getBucket(1);
        assertEq(uint8(b.status), uint8(T.BucketStatus.EXERCISED));
        assertGt(b.accPayout[0], 0, "USDC payout credited");
        assertEq(router.positionList().length, 0);
        _assertAccounting(_ids(id));

        // rehedge at the same distance below the new oracle price; a seller provides that chunk
        _settleOracle();
        int24 newStrike = BucketLib.snap(PP.getTWAP() + floorOffset, params.gridSpacing);
        _sellPuts(newStrike, 100 ether);
        vm.prank(keeper);
        uint32 nb = router.rehedge(1);
        assertEq(uint8(router.getBucket(1).status), uint8(T.BucketStatus.MIGRATED));
        T.BucketView memory s = router.getBucket(nb);
        assertEq(uint8(s.status), uint8(T.BucketStatus.ACTIVE));
        assertEq(s.totalNotional, n, "whole notional re-hedged");
        assertEq(PP.numberOfLegs(address(router)), 1);

        // the holder migrates lazily and can still exit with the payout
        uint256 usdcBefore = USDC.balanceOf(alice);
        vm.prank(alice);
        (uint256 ethOut, uint256 usdcOut) = router.unwind(_unwindParams(id, n, T.UnwindMode.RETURN_RESERVE));
        console2.log("after exercise + rehedge, exit ETH / USDC", ethOut, usdcOut);
        assertEq(USDC.balanceOf(alice) - usdcBefore, usdcOut);
        assertGt(usdcOut, 1000e6, "put payout reaches the holder");
        _assertAccounting(new uint256[](0));
    }

    function test_fork_rehedge_noneModeKeepsPayout() public {
        int24 strike = _targetStrike(9000);
        _sellPuts(strike, 100 ether);
        uint256 id = _buy(alice, 20_000e6, 9000, 5000, T.RehedgeMode.NONE);
        _moveTickTo(strike + 480 + 1500);
        _settleOracle(200);
        _forceExercise();
        vm.prank(keeper);
        router.reconcile();
        // nothing to re-hedge for NONE holders
        vm.prank(keeper);
        vm.expectRevert(T.NothingToDo.selector);
        router.rehedge(1);
        vm.prank(alice);
        (, uint256 usdc) = router.claim(id);
        assertGt(usdc, 1000e6, "payout claimable");
    }

    // ------------------------------------------------------------------ receipts, liquidation, access

    function test_fork_receiptTransferMovesProtection() public {
        _sellPuts(_targetStrike(9000), 100 ether);
        uint256 id = _buy(alice, 20_000e6);
        uint128 n = router.getPosition(id).notional;
        vm.prank(alice);
        (bool ok,) = address(router).call(abi.encodeWithSignature("transfer(address,uint256,uint256)", bob, id, 1));
        assertTrue(ok);
        assertEq(router.ownerOf(id), bob);
        vm.prank(alice);
        vm.expectRevert(T.NotPositionOwner.selector);
        router.unwind(_unwindParams(id, n, T.UnwindMode.RETURN_RESERVE));
        vm.prank(bob);
        router.unwind(_unwindParams(id, n, T.UnwindMode.RETURN_RESERVE));
    }

    function test_fork_liquidateUser() public {
        _sellPuts(_targetStrike(9000), 100 ether);
        uint256 id = _buy(alice, 20_000e6);
        vm.prank(keeper);
        vm.expectRevert(T.NotLiquidatable.selector);
        router.liquidateUser(id);

        // raise the maintenance level above the position's equity (owner action, bounded)
        T.Params memory p = params;
        p.minReserveBps = 1000;
        p.maxReserveBps = 2000;
        p.maintenanceBps = 900;
        vm.prank(timelock);
        router.setParams(p);

        uint256 wethBefore = WETH.balanceOf(alice);
        vm.prank(keeper);
        router.liquidateUser(id);
        assertEq(router.ownerOf(id), address(0));
        assertGt(WETH.balanceOf(alice), wethBefore, "remainder returned to the holder");
        assertEq(PP.numberOfLegs(address(router)), 0);
    }

    function test_fork_pauseBlocksEntriesOnly() public {
        _sellPuts(_targetStrike(9000), 100 ether);
        uint256 id = _buy(alice, 20_000e6);
        vm.prank(guardian);
        router.setEntriesPaused(true);
        deal(address(USDC), bob, 1000e6);
        vm.startPrank(bob);
        USDC.approve(address(router), 1000e6);
        vm.expectRevert(T.EntriesPaused.selector);
        router.protectedBuy(_buyParams(1000e6, 9000, 5000, T.RehedgeMode.TRAILING_PCT));
        vm.stopPrank();
        uint128 n = router.getPosition(id).notional;
        vm.prank(alice);
        router.unwind(_unwindParams(id, n, T.UnwindMode.RETURN_RESERVE));
    }

    function test_fork_accessControl() public {
        vm.expectRevert(T.Unauthorized.selector);
        router.setParams(params);
        vm.expectRevert(T.Unauthorized.selector);
        router.setEntriesPaused(true);
        T.Params memory p = params;
        p.maxReserveBps = 5000;
        vm.prank(timelock);
        vm.expectRevert(T.InvalidParams.selector);
        router.setParams(p);
        // modules refuse direct calls
        vm.expectRevert(T.NotDelegated.selector);
        IProtectedBuyRouter(dep.modules.user).topUp{value: 1}(1, 1);
        vm.expectRevert(T.NotDelegated.selector);
        IProtectedBuyRouter(dep.modules.keeper).checkpoint(1);
    }

    // ------------------------------------------------------------------ helpers

    function _forceExercise() internal {
        address exercisor = makeAddr("pbr-exercisor");
        vm.etch(exercisor, "");
        deal(address(USDC), exercisor, 100_000e6);
        deal(address(WETH), exercisor, 100 ether);
        vm.startPrank(exercisor);
        USDC.approve(address(CT_QUOTE), type(uint256).max);
        WETH.approve(address(CT_ASSET), type(uint256).max);
        CT_QUOTE.deposit(100_000e6, exercisor);
        CT_ASSET.deposit(100 ether, exercisor);
        (bool ok,) = address(PP)
            .call(
                abi.encodeWithSignature(
                    "dispatchFrom(uint256[],address,uint256[],uint256[],uint256)",
                    new uint256[](0),
                    address(router),
                    router.positionList(),
                    new uint256[](0),
                    uint256(0)
                )
            );
        vm.stopPrank();
        require(ok, "force exercise failed");
    }

    function _ethToUsdcAt(uint256 eth, int24 tick) internal pure returns (uint256) {
        return BucketLibView.assetToQuote(eth, tick);
    }
}

import {BucketLib} from "src/libraries/BucketLib.sol";

library BucketLibView {
    function assetToQuote(uint256 eth, int24 tick) internal pure returns (uint256) {
        return BucketLib.assetToQuote(eth, tick, false);
    }
}
