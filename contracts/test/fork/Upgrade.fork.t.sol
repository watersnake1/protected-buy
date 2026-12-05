// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";
import {IProtectedBuyRouterTypes as T, IProtectedBuyRouter} from "src/interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool} from "src/interfaces/IPanoptic.sol";
import {IWETH} from "src/interfaces/IWETH.sol";
import {RouterBase} from "src/router/RouterBase.sol";
import {MainnetAddresses as M} from "src/libraries/MainnetAddresses.sol";
import {DeployLib} from "script/DeployLib.sol";
import {RouterForkBase} from "./RouterForkBase.sol";

/// @notice A module adding a function: runs on the router's storage once routed.
contract ExtraModule is RouterBase {
    constructor() RouterBase(IPanopticPool(M.PANOPTIC_POOL_USDC_WETH), ISignatureTransfer(M.PERMIT2), IWETH(M.WETH)) {}

    function routedSelectors() external pure returns (bytes4[] memory s) {
        s = new bytes4[](1);
        s[0] = ExtraModule.positionsOpened.selector;
    }

    function positionsOpened() external view onlyDelegated returns (uint256) {
        return nextPositionId - 1;
    }
}

/// @notice A one-off migration, run by delegatecall from `setModules`.
contract TestMigration is RouterBase {
    error MigrationFailed();

    constructor() RouterBase(IPanopticPool(M.PANOPTIC_POOL_USDC_WETH), ISignatureTransfer(M.PERMIT2), IWETH(M.WETH)) {}

    function migrate(uint96 keeperBounty) external onlyDelegated {
        if (!_reentrancyGuardEntered()) revert Unauthorized();
        _params.keeperBounty = keeperBounty;
    }

    function fail() external pure {
        revert MigrationFailed();
    }
}

/// @notice Claims to be a module but was built for another market.
contract ForeignModule {
    function routedSelectors() external pure returns (bytes4[] memory s) {
        s = new bytes4[](1);
        s[0] = bytes4(0x12345678);
    }

    function PANOPTIC_POOL() external pure returns (address) {
        return address(0xBEEF);
    }

    function WETH() external pure returns (address) {
        return M.WETH;
    }

    function PERMIT2() external pure returns (address) {
        return M.PERMIT2;
    }
}

interface IExtra {
    function positionsOpened() external view returns (uint256);

    function reconcileInternal() external;
}

/// @notice Replacing the router's modules: routing, access, rejection of bad modules, migrations, and that positions
///         and accounting carry over unchanged.
contract UpgradeForkTest is RouterForkBase {
    function _setModules(DeployLib.Modules memory m) internal {
        vm.prank(upgrader);
        router.setModules(m.keeper, DeployLib.others(m), address(0), "");
    }

    function _withExtra(address[] memory list, address extra) internal pure returns (address[] memory out) {
        out = new address[](list.length + 1);
        for (uint256 i; i < list.length; i++) {
            out[i] = list[i];
        }
        out[list.length] = extra;
    }

    // ------------------------------------------------------------------ routing

    function test_fork_routes_matchModules() public {
        DeployLib.Modules memory m = dep.modules;
        assertEq(router.upgrader(), upgrader);
        assertEq(router.keeperModule(), m.keeper);
        assertEq(router.moduleOf(IProtectedBuyRouter.protectedBuy.selector), m.buy);
        assertEq(router.moduleOf(IProtectedBuyRouter.unwind.selector), m.user);
        assertEq(router.moduleOf(IProtectedBuyRouter.getPosition.selector), m.view_);
        assertEq(router.moduleOf(IProtectedBuyRouter.rehedge.selector), m.keeper);
        (bytes4[] memory sels, address[] memory mods) = router.routes();
        assertEq(sels.length, 19, "5 keeper + 1 buy + 5 user + 8 view");
        for (uint256 i; i < sels.length; i++) {
            assertEq(router.moduleOf(sels[i]), mods[i]);
        }

        // unknown functions, and the keeper's internal reconcile hook, are not routed
        vm.expectRevert(T.UnknownFunction.selector);
        IExtra(address(router)).positionsOpened();
        vm.expectRevert(T.UnknownFunction.selector);
        IExtra(address(router)).reconcileInternal();
        // modules refuse direct calls
        vm.expectRevert(T.NotDelegated.selector);
        IProtectedBuyRouter(m.buy).protectedBuy(_buyParams(1000e6, 9000, 5000, T.RehedgeMode.TRAILING_PCT));
    }

    // ------------------------------------------------------------------ upgrade with live positions

    function test_fork_upgrade_keepsPositionsAndAccounting() public {
        int24 strike = _targetStrike(9000);
        _sellPuts(strike, 200 ether);
        uint256 a = _buy(alice, 20_000e6);
        uint256 b = _buy(bob, 10_000e6);
        _churn(2);

        T.PositionView memory pa = router.getPosition(a);
        T.PositionView memory pb = router.getPosition(b);
        T.BucketView memory bucket = router.getBucket(pa.bucketId);
        (int256 eqA,) = router.positionEquityEth(a);
        uint256 health = router.accountHealthBps();
        uint256[] memory list = router.positionList();
        int256 ins = router.insurance(1);

        // new modules, plus one that adds a function
        DeployLib.Modules memory m = DeployLib.deployModules(DeployLib.mainnetVenue());
        address extra = address(new ExtraModule());
        vm.prank(upgrader);
        router.setModules(m.keeper, _withExtra(DeployLib.others(m), extra), address(0), "");

        assertEq(router.keeperModule(), m.keeper);
        assertEq(router.moduleOf(IProtectedBuyRouter.protectedBuy.selector), m.buy);
        assertEq(router.moduleOf(IProtectedBuyRouter.claim.selector), m.user);
        assertEq(router.moduleOf(IProtectedBuyRouter.params.selector), m.view_);
        (bytes4[] memory sels,) = router.routes();
        assertEq(sels.length, 20);
        assertEq(IExtra(address(router)).positionsOpened(), 2, "new function runs on the router's storage");

        // same router, same records
        assertEq(abi.encode(router.getPosition(a)), abi.encode(pa), "position a");
        assertEq(abi.encode(router.getPosition(b)), abi.encode(pb), "position b");
        assertEq(abi.encode(router.getBucket(pa.bucketId)), abi.encode(bucket), "bucket");
        (int256 eqA2,) = router.positionEquityEth(a);
        assertEq(eqA2, eqA);
        assertEq(router.accountHealthBps(), health);
        assertEq(router.positionList(), list);
        assertEq(router.insurance(1), ins);
        assertEq(dep.router.balanceOf(alice, a), 1, "receipt");

        // and everything keeps working on the new code
        vm.prank(alice);
        router.unwind(_unwindParams(a, pa.notional / 2, T.UnwindMode.RETURN_RESERVE));
        uint256 c = _buy(carol, 5000e6);
        vm.prank(keeper);
        router.checkpoint(pa.bucketId);
        vm.prank(bob);
        router.unwind(_unwindParams(b, pb.notional, T.UnwindMode.RETURN_RESERVE));
        _assertAccounting(_ids(a, c));
    }

    function test_fork_upgrade_dropsFunctionsNoModuleClaims() public {
        DeployLib.Modules memory m = dep.modules;
        address[] memory two = new address[](2);
        (two[0], two[1]) = (m.buy, m.user);
        vm.prank(upgrader);
        router.setModules(m.keeper, two, address(0), "");
        (bytes4[] memory sels,) = router.routes();
        assertEq(sels.length, 11);
        assertEq(router.moduleOf(IProtectedBuyRouter.getPosition.selector), address(0));
        vm.expectRevert(T.UnknownFunction.selector);
        router.getPosition(1);

        _setModules(m); // and back
        router.getPosition(1);
    }

    // ------------------------------------------------------------------ access

    function test_fork_upgrade_onlyUpgrader() public {
        DeployLib.Modules memory m = dep.modules;
        address[] memory others = DeployLib.others(m);
        address[3] memory notUpgrader = [timelock, guardian, alice];
        for (uint256 i; i < notUpgrader.length; i++) {
            vm.startPrank(notUpgrader[i]);
            vm.expectRevert(T.Unauthorized.selector);
            router.setModules(m.keeper, others, address(0), "");
            vm.expectRevert(T.Unauthorized.selector);
            router.setUpgrader(notUpgrader[i]);
            vm.stopPrank();
        }
    }

    function test_fork_upgrade_handOverAndFreeze() public {
        DeployLib.Modules memory m = dep.modules;
        address next = makeAddr("next upgrader");
        vm.prank(upgrader);
        router.setUpgrader(next);
        assertEq(router.upgrader(), next);
        vm.prank(upgrader);
        vm.expectRevert(T.Unauthorized.selector);
        router.setModules(m.keeper, DeployLib.others(m), address(0), "");
        vm.prank(next);
        router.setModules(m.keeper, DeployLib.others(m), address(0), "");

        // freeze: nobody can replace the modules again
        vm.prank(next);
        router.setUpgrader(address(0));
        assertEq(router.upgrader(), address(0));
        vm.prank(next);
        vm.expectRevert(T.Unauthorized.selector);
        router.setModules(m.keeper, DeployLib.others(m), address(0), "");
        vm.prank(address(0));
        vm.expectRevert(T.Unauthorized.selector);
        router.setModules(m.keeper, DeployLib.others(m), address(0), "");
    }

    // ------------------------------------------------------------------ rejected module sets

    function test_fork_upgrade_rejectsBadModules() public {
        DeployLib.Modules memory m = dep.modules;
        address[] memory others = DeployLib.others(m);
        vm.startPrank(upgrader);

        // a selector claimed twice
        vm.expectRevert(abi.encodeWithSelector(T.SelectorClash.selector, IProtectedBuyRouter.reconcile.selector));
        router.setModules(m.keeper, _withExtra(others, m.keeper), address(0), "");
        // no code
        vm.expectRevert(abi.encodeWithSelector(T.InvalidModule.selector, address(0)));
        router.setModules(address(0), others, address(0), "");
        vm.expectRevert(abi.encodeWithSelector(T.InvalidModule.selector, alice));
        router.setModules(m.keeper, _withExtra(others, alice), address(0), "");
        // built for another market
        address foreign = address(new ForeignModule());
        vm.expectRevert(abi.encodeWithSelector(T.InvalidModule.selector, foreign));
        router.setModules(m.keeper, _withExtra(others, foreign), address(0), "");
        vm.stopPrank();

        assertEq(router.moduleOf(IProtectedBuyRouter.protectedBuy.selector), m.buy, "routing unchanged");
    }

    // ------------------------------------------------------------------ migrations

    function test_fork_upgrade_runsMigrationOnce() public {
        DeployLib.Modules memory m = dep.modules;
        TestMigration mig = new TestMigration();
        vm.prank(upgrader);
        router.setModules(
            m.keeper, DeployLib.others(m), address(mig), abi.encodeCall(TestMigration.migrate, (0.0005 ether))
        );
        assertEq(router.params().keeperBounty, 0.0005 ether, "migration wrote the router's storage");
        // the migration is not routed afterwards
        vm.expectRevert(T.UnknownFunction.selector);
        TestMigration(address(router)).migrate(1);
    }

    function test_fork_upgrade_failedMigrationRevertsEverything() public {
        DeployLib.Modules memory fresh = DeployLib.deployModules(DeployLib.mainnetVenue());
        TestMigration mig = new TestMigration();
        vm.prank(upgrader);
        vm.expectRevert(TestMigration.MigrationFailed.selector);
        router.setModules(fresh.keeper, DeployLib.others(fresh), address(mig), abi.encodeCall(TestMigration.fail, ()));
        assertEq(router.keeperModule(), dep.modules.keeper, "old modules still in place");
        assertEq(router.moduleOf(IProtectedBuyRouter.protectedBuy.selector), dep.modules.buy);
    }

    // ------------------------------------------------------------------ through the timelock

    /// @dev The mainnet deployment's upgrader is a 7-day timelock: holders see the proposal and can leave first.
    function test_fork_upgrade_throughTimelock_holdersCanExitFirst() public {
        address multisig = makeAddr("multisig");
        vm.etch(multisig, "");
        address[] memory roles = new address[](1);
        roles[0] = multisig;
        TimelockController tl = new TimelockController(7 days, roles, roles, address(0));
        vm.prank(upgrader);
        router.setUpgrader(address(tl));

        _sellPuts(_targetStrike(9000), 100 ether);
        uint256 a = _buy(alice, 20_000e6);

        DeployLib.Modules memory m = DeployLib.deployModules(DeployLib.mainnetVenue());
        bytes memory data = DeployLib.setModulesCall(m);
        vm.prank(multisig);
        tl.schedule(address(router), 0, data, bytes32(0), bytes32(0), 7 days);

        // not before the delay
        vm.warp(vm.getBlockTimestamp() + 6 days);
        vm.prank(multisig);
        vm.expectRevert();
        tl.execute(address(router), 0, data, bytes32(0), bytes32(0));

        // meanwhile alice leaves on the old code
        uint128 n = router.getPosition(a).notional;
        _settleOracle();
        vm.prank(alice);
        router.unwind(_unwindParams(a, n, T.UnwindMode.RETURN_RESERVE));
        assertEq(router.ownerOf(a), address(0));

        vm.warp(vm.getBlockTimestamp() + 1 days);
        vm.prank(multisig);
        tl.execute(address(router), 0, data, bytes32(0), bytes32(0));
        assertEq(router.keeperModule(), m.keeper);
        assertEq(router.moduleOf(IProtectedBuyRouter.protectedBuy.selector), m.buy);
    }
}
