// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {ProxyAdmin} from "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
import {ITransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";
import {ProtectedBuyRouter} from "src/ProtectedBuyRouter.sol";
import {IProtectedBuyRouterTypes as T, IProtectedBuyRouter} from "src/interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool} from "src/interfaces/IPanoptic.sol";
import {IWETH} from "src/interfaces/IWETH.sol";
import {UserModule} from "src/router/UserModule.sol";
import {MainnetAddresses as M} from "src/libraries/MainnetAddresses.sol";
import {DeployLib} from "script/DeployLib.sol";
import {RouterForkBase} from "./RouterForkBase.sol";

/// @notice A next version of the router: a new function, and a one-off migration run through `upgradeAndCall`.
contract RouterV2 is ProtectedBuyRouter {
    error MigrationFailed();

    constructor(ProtectedBuyRouter.Modules memory m)
        ProtectedBuyRouter(
            IPanopticPool(M.PANOPTIC_POOL_USDC_WETH),
            IERC20(M.WETH),
            ISignatureTransfer(M.PERMIT2),
            IWETH(M.WETH),
            DeployLib.WETH_MAX_BOUNTY,
            m
        )
    {}

    function positionsOpened() external view returns (uint256) {
        return nextPositionId - 1;
    }

    function migrate(uint96 keeperBounty) external reinitializer(2) {
        _params.keeperBounty = keeperBounty;
    }

    function fail() external reinitializer(2) {
        if (nextPositionId != 0) revert MigrationFailed();
    }
}

/// @notice Claims to be a module but was built for another market.
contract ForeignModule {
    address public immutable KEEPER_MODULE;

    constructor(address keeper) {
        KEEPER_MODULE = keeper;
    }

    function routedSelectors() external pure returns (bytes4[] memory s) {
        s = new bytes4[](1);
        s[0] = IProtectedBuyRouter.protectedBuy.selector;
    }

    function PANOPTIC_POOL() external pure returns (address) {
        return address(0xBEEF);
    }

    function ASSET() external pure returns (address) {
        return M.WETH;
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

/// @notice The router as an OpenZeppelin TransparentUpgradeableProxy: wiring, who may upgrade, migrations, rejected
///         releases, and that positions and accounting carry over an upgrade unchanged.
contract UpgradeForkTest is RouterForkBase {
    function _proxy() internal view returns (ITransparentUpgradeableProxy) {
        return ITransparentUpgradeableProxy(address(router));
    }

    function _releaseV2() internal returns (DeployLib.Release memory r) {
        r = DeployLib.deployRelease(DeployLib.venueOf(dep.router));
        r.implementation = new RouterV2(r.modules);
    }

    function _copy(ProtectedBuyRouter.Modules memory m) internal pure returns (ProtectedBuyRouter.Modules memory) {
        return ProtectedBuyRouter.Modules(m.keeper, m.buy, m.user, m.view_);
    }

    function _upgrade(DeployLib.Release memory r, bytes memory data) internal {
        vm.prank(upgrader);
        dep.proxyAdmin.upgradeAndCall(_proxy(), address(r.implementation), data);
    }

    // ------------------------------------------------------------------ wiring

    function test_fork_proxy_wiring() public {
        ProtectedBuyRouter.Modules memory m = dep.modules;
        assertEq(DeployLib.adminOf(address(router)), address(dep.proxyAdmin));
        assertEq(dep.proxyAdmin.owner(), upgrader);
        assertEq(DeployLib.implementationOf(address(router)), address(dep.implementation));
        assertEq(router.KEEPER_MODULE(), m.keeper);
        assertEq(router.moduleOf(IProtectedBuyRouter.protectedBuy.selector), m.buy);
        assertEq(router.moduleOf(IProtectedBuyRouter.unwind.selector), m.user);
        assertEq(router.moduleOf(IProtectedBuyRouter.getPosition.selector), m.view_);
        assertEq(router.moduleOf(IProtectedBuyRouter.rehedge.selector), m.keeper);
        assertEq(router.nextPositionId(), 1);

        // unknown functions, and the keeper's internal reconcile hook, are not routed
        vm.expectRevert(T.UnknownFunction.selector);
        IExtra(address(router)).positionsOpened();
        vm.expectRevert(T.UnknownFunction.selector);
        IExtra(address(router)).reconcileInternal();
        // modules refuse direct calls
        vm.expectRevert(T.NotDelegated.selector);
        IProtectedBuyRouter(m.buy).protectedBuy(_buyParams(1000e6, 9000, 5000, T.RehedgeMode.TRAILING_PCT));
        // the implementation is locked and only works through the proxy
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        dep.implementation.initialize(alice, alice, dep.adapter, params);
        vm.expectRevert(T.NotDelegated.selector);
        IProtectedBuyRouter(address(dep.implementation)).getPosition(1);
        // and the proxy cannot be initialized twice
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        dep.router.initialize(alice, alice, dep.adapter, params);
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
        (int256 eqA,) = router.positionEquityAsset(a);
        uint256 health = router.accountHealthBps();
        uint256[] memory list = router.positionList();
        int256 ins = router.insurance(1);

        DeployLib.Release memory r = _releaseV2();
        _upgrade(r, "");
        DeployLib.checkRelease(dep.router, r);
        assertEq(IExtra(address(router)).positionsOpened(), 2, "new function runs on the proxy's storage");

        // same router, same records
        assertEq(abi.encode(router.getPosition(a)), abi.encode(pa), "position a");
        assertEq(abi.encode(router.getPosition(b)), abi.encode(pb), "position b");
        assertEq(abi.encode(router.getBucket(pa.bucketId)), abi.encode(bucket), "bucket");
        (int256 eqA2,) = router.positionEquityAsset(a);
        assertEq(eqA2, eqA);
        assertEq(router.accountHealthBps(), health);
        assertEq(router.positionList(), list);
        assertEq(router.insurance(1), ins);
        assertEq(dep.router.balanceOf(alice, a), 1, "receipt");
        assertEq(dep.router.owner(), timelock);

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

    // ------------------------------------------------------------------ access

    function test_fork_upgrade_onlyProxyAdminOwner() public {
        DeployLib.Release memory r = DeployLib.deployRelease(DeployLib.venueOf(dep.router));
        address[3] memory notUpgrader = [timelock, guardian, alice];
        for (uint256 i; i < notUpgrader.length; i++) {
            vm.startPrank(notUpgrader[i]);
            vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, notUpgrader[i]));
            dep.proxyAdmin.upgradeAndCall(_proxy(), address(r.implementation), "");
            // the proxy's own upgrade function only answers its ProxyAdmin; anyone else reaches the router
            vm.expectRevert(T.UnknownFunction.selector);
            _proxy().upgradeToAndCall(address(r.implementation), "");
            vm.stopPrank();
        }
        // nor the upgrader, other than through the ProxyAdmin
        vm.prank(upgrader);
        vm.expectRevert(T.UnknownFunction.selector);
        _proxy().upgradeToAndCall(address(r.implementation), "");
        assertEq(DeployLib.implementationOf(address(router)), address(dep.implementation));
    }

    function test_fork_upgrade_handOverAndFreeze() public {
        DeployLib.Release memory r = DeployLib.deployRelease(DeployLib.venueOf(dep.router));
        address next = makeAddr("next upgrader");
        vm.prank(upgrader);
        dep.proxyAdmin.transferOwnership(next);
        vm.prank(upgrader);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, upgrader));
        dep.proxyAdmin.upgradeAndCall(_proxy(), address(r.implementation), "");
        vm.prank(next);
        dep.proxyAdmin.upgradeAndCall(_proxy(), address(r.implementation), "");
        DeployLib.checkRelease(dep.router, r);

        // freeze: nobody can upgrade again
        vm.prank(next);
        dep.proxyAdmin.renounceOwnership();
        assertEq(dep.proxyAdmin.owner(), address(0));
        vm.prank(next);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, next));
        dep.proxyAdmin.upgradeAndCall(_proxy(), address(dep.implementation), "");
    }

    // ------------------------------------------------------------------ rejected releases

    function test_fork_release_rejectsBadModules() public {
        ProtectedBuyRouter.Modules memory m = dep.modules;
        IPanopticPool pp = IPanopticPool(M.PANOPTIC_POOL_USDC_WETH);
        ISignatureTransfer p2 = ISignatureTransfer(M.PERMIT2);
        IWETH weth = IWETH(M.WETH);

        // no code
        ProtectedBuyRouter.Modules memory bad = _copy(m);
        bad.view_ = alice;
        vm.expectRevert(abi.encodeWithSelector(T.InvalidModule.selector, alice));
        new ProtectedBuyRouter(pp, IERC20(M.WETH), p2, weth, DeployLib.WETH_MAX_BOUNTY, bad);
        // built for another market
        bad = _copy(m);
        bad.buy = address(new ForeignModule(m.keeper));
        vm.expectRevert(abi.encodeWithSelector(T.InvalidModule.selector, bad.buy));
        new ProtectedBuyRouter(pp, IERC20(M.WETH), p2, weth, DeployLib.WETH_MAX_BOUNTY, bad);
        // same Panoptic market, but protecting the other token
        bad = _copy(m);
        bad.user = address(new UserModule(pp, IERC20(M.USDC), p2, weth, m.keeper));
        vm.expectRevert(abi.encodeWithSelector(T.InvalidModule.selector, bad.user));
        new ProtectedBuyRouter(pp, IERC20(M.WETH), p2, weth, DeployLib.WETH_MAX_BOUNTY, bad);
        // built for another keeper
        bad = _copy(m);
        bad.user = address(new UserModule(pp, IERC20(M.WETH), p2, weth, makeAddr("other keeper")));
        vm.expectRevert(abi.encodeWithSelector(T.InvalidModule.selector, bad.user));
        new ProtectedBuyRouter(pp, IERC20(M.WETH), p2, weth, DeployLib.WETH_MAX_BOUNTY, bad);
        // in the wrong place: its functions would not be routed to it
        bad = _copy(m);
        (bad.user, bad.view_) = (m.view_, m.user);
        vm.expectRevert(abi.encodeWithSelector(T.InvalidModule.selector, m.view_));
        new ProtectedBuyRouter(pp, IERC20(M.WETH), p2, weth, DeployLib.WETH_MAX_BOUNTY, bad);
    }

    // ------------------------------------------------------------------ migrations

    function test_fork_upgrade_runsMigrationOnce() public {
        _upgrade(_releaseV2(), abi.encodeCall(RouterV2.migrate, (0.0005 ether)));
        assertEq(router.params().keeperBounty, 0.0005 ether, "migration wrote the proxy's storage");
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        RouterV2(payable(address(router))).migrate(1);
    }

    function test_fork_upgrade_failedMigrationRevertsEverything() public {
        DeployLib.Release memory r = _releaseV2();
        vm.prank(upgrader);
        vm.expectRevert(RouterV2.MigrationFailed.selector);
        dep.proxyAdmin.upgradeAndCall(_proxy(), address(r.implementation), abi.encodeCall(RouterV2.fail, ()));
        assertEq(DeployLib.implementationOf(address(router)), address(dep.implementation), "old release in place");
    }

    // ------------------------------------------------------------------ through the timelock

    /// @dev The mainnet ProxyAdmin is owned by a 7-day timelock: holders see the proposal and can leave first.
    function test_fork_upgrade_throughTimelock_holdersCanExitFirst() public {
        address multisig = makeAddr("multisig");
        vm.etch(multisig, "");
        address[] memory roles = new address[](1);
        roles[0] = multisig;
        TimelockController tl = new TimelockController(7 days, roles, roles, address(0));
        vm.prank(upgrader);
        dep.proxyAdmin.transferOwnership(address(tl));

        _sellPuts(_targetStrike(9000), 100 ether);
        uint256 a = _buy(alice, 20_000e6);

        DeployLib.Release memory r = DeployLib.deployRelease(DeployLib.venueOf(dep.router));
        bytes memory data = DeployLib.upgradeCall(dep.router, r, "");
        address admin = address(dep.proxyAdmin);
        vm.prank(multisig);
        tl.schedule(admin, 0, data, bytes32(0), bytes32(0), 7 days);

        // not before the delay
        vm.warp(vm.getBlockTimestamp() + 6 days);
        vm.prank(multisig);
        vm.expectRevert();
        tl.execute(admin, 0, data, bytes32(0), bytes32(0));

        // meanwhile alice leaves on the old code
        uint128 n = router.getPosition(a).notional;
        _settleOracle();
        vm.prank(alice);
        router.unwind(_unwindParams(a, n, T.UnwindMode.RETURN_RESERVE));
        assertEq(router.ownerOf(a), address(0));

        vm.warp(vm.getBlockTimestamp() + 1 days);
        vm.prank(multisig);
        tl.execute(admin, 0, data, bytes32(0), bytes32(0));
        DeployLib.checkRelease(dep.router, r);
    }
}
