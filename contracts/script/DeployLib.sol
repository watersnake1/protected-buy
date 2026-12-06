// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {ERC1967Utils} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Utils.sol";
import {ProxyAdmin} from "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
import {
    ITransparentUpgradeableProxy,
    TransparentUpgradeableProxy
} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";
import {IUniswapV3Pool} from "univ3-core/interfaces/IUniswapV3Pool.sol";

import {ProtectedBuyRouter} from "src/ProtectedBuyRouter.sol";
import {BuyModule} from "src/router/BuyModule.sol";
import {UserModule} from "src/router/UserModule.sol";
import {KeeperModule} from "src/router/KeeperModule.sol";
import {ViewModule} from "src/router/ViewModule.sol";
import {SwapAdapterV3Direct} from "src/adapters/SwapAdapterV3Direct.sol";
import {IProtectedBuyRouter, IProtectedBuyRouterTypes} from "src/interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool} from "src/interfaces/IPanoptic.sol";
import {IWETH} from "src/interfaces/IWETH.sol";
import {MainnetAddresses as M} from "src/libraries/MainnetAddresses.sol";

/// @notice Shared deployment logic for the deploy scripts and the fork tests.
library DeployLib {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    /// @notice A router: a TransparentUpgradeableProxy (`router`, the address users and Panoptic see) in front of a
    ///         release, and the ProxyAdmin the proxy created (owned by the upgrade timelock).
    struct Deployment {
        ProtectedBuyRouter router;
        ProxyAdmin proxyAdmin;
        SwapAdapterV3Direct adapter;
        ProtectedBuyRouter implementation;
        ProtectedBuyRouter.Modules modules;
    }

    /// @notice One version of the router's code for one market: an implementation and the modules it forwards to.
    struct Release {
        ProtectedBuyRouter implementation;
        ProtectedBuyRouter.Modules modules;
    }

    /// @notice Where the router trades: the Panoptic market and the Uniswap v3 pool it is built on.
    struct Venue {
        IPanopticPool panopticPool;
        IUniswapV3Pool swapPool;
        ISignatureTransfer permit2;
        IWETH weth;
    }

    /// @notice Spec §3 defaults.
    function defaultParams() internal pure returns (IProtectedBuyRouterTypes.Params memory) {
        return IProtectedBuyRouterTypes.Params({
            minReserveBps: 200,
            maxReserveBps: 2000,
            usdcReserveShareBps: 5000,
            insuranceFeeBps: 5,
            maintenanceBps: 150,
            minHealthBps: 15_000,
            maxRehedgesPerWindow: 3,
            rehedgeWindow: 1 days,
            gridSpacing: 250, // ≈ 2.5% price steps
            width: 96, // 960 ticks ≈ 10% total range
            keeperTickTolerance: 300,
            keeperBounty: 0.001 ether,
            liquidationBounty: 0.002 ether
        });
    }

    function mainnetVenue() internal pure returns (Venue memory) {
        return Venue({
            panopticPool: IPanopticPool(M.PANOPTIC_POOL_USDC_WETH),
            swapPool: IUniswapV3Pool(M.V3_USDC_WETH_500),
            permit2: ISignatureTransfer(M.PERMIT2),
            weth: IWETH(M.WETH)
        });
    }

    function deployMainnet(
        address owner,
        address guardian,
        address upgrader,
        IProtectedBuyRouterTypes.Params memory params
    ) internal returns (Deployment memory) {
        return deploy(mainnetVenue(), owner, guardian, upgrader, params);
    }

    /// @notice Deploy the swap adapter and a release for `venue`, then the proxy, initialized, whose ProxyAdmin is
    ///         owned by `upgrader`.
    function deploy(
        Venue memory venue,
        address owner,
        address guardian,
        address upgrader,
        IProtectedBuyRouterTypes.Params memory params
    ) internal returns (Deployment memory d) {
        d.adapter = new SwapAdapterV3Direct(venue.swapPool);
        Release memory r = deployRelease(venue);
        (d.implementation, d.modules) = (r.implementation, r.modules);
        bytes memory init = abi.encodeCall(ProtectedBuyRouter.initialize, (owner, guardian, d.adapter, params));
        d.router = ProtectedBuyRouter(
            payable(address(new TransparentUpgradeableProxy(address(r.implementation), upgrader, init)))
        );
        d.proxyAdmin = ProxyAdmin(adminOf(address(d.router)));
    }

    /// @notice Fresh modules and an implementation for `venue`: for a new router, or to upgrade an existing one. The
    ///         implementation's constructor checks the modules.
    function deployRelease(Venue memory venue) internal returns (Release memory r) {
        ProtectedBuyRouter.Modules memory m;
        m.keeper = address(new KeeperModule(venue.panopticPool, venue.permit2, venue.weth));
        m.buy = address(new BuyModule(venue.panopticPool, venue.permit2, venue.weth, m.keeper));
        m.user = address(new UserModule(venue.panopticPool, venue.permit2, venue.weth, m.keeper));
        m.view_ = address(new ViewModule(venue.panopticPool, venue.permit2, venue.weth, m.keeper));
        r.modules = m;
        r.implementation = new ProtectedBuyRouter(venue.panopticPool, venue.permit2, venue.weth, m);
    }

    /// @notice The market of a live router, to build a release for it.
    function venueOf(ProtectedBuyRouter router) internal view returns (Venue memory) {
        return Venue({
            panopticPool: IPanopticPool(address(router.PANOPTIC_POOL())),
            swapPool: IUniswapV3Pool(address(0)), // not needed for a release
            permit2: ISignatureTransfer(address(router.PERMIT2())),
            weth: IWETH(address(router.WETH()))
        });
    }

    /// @notice The proxy's admin (its ProxyAdmin contract), from the ERC-1967 slot.
    function adminOf(address proxy) internal view returns (address) {
        return address(uint160(uint256(vm.load(proxy, ERC1967Utils.ADMIN_SLOT))));
    }

    /// @notice The proxy's implementation, from the ERC-1967 slot.
    function implementationOf(address proxy) internal view returns (address) {
        return address(uint160(uint256(vm.load(proxy, ERC1967Utils.IMPLEMENTATION_SLOT))));
    }

    /// @notice Revert unless `d.router` is wired as intended: roles, upgrade rights and the release behind it.
    function check(Deployment memory d, address owner, address guardian, address upgrader) internal view {
        ProtectedBuyRouter r = d.router;
        require(r.owner() == owner, "DeployLib: owner");
        require(r.guardian() == guardian, "DeployLib: guardian");
        require(address(r.swapAdapter()) == address(d.adapter), "DeployLib: swap adapter");
        require(
            r.nextPositionId() == 1 && IProtectedBuyRouter(address(r)).bucketCount() == 0, "DeployLib: not initialized"
        );
        require(adminOf(address(r)) == address(d.proxyAdmin), "DeployLib: proxy admin");
        require(d.proxyAdmin.owner() == upgrader, "DeployLib: upgrader");
        checkRelease(r, Release(d.implementation, d.modules));
    }

    /// @notice Revert unless `router` runs release `rel` (after a deployment or an upgrade).
    function checkRelease(ProtectedBuyRouter router, Release memory rel) internal view {
        require(implementationOf(address(router)) == address(rel.implementation), "DeployLib: implementation");
        ProtectedBuyRouter.Modules memory m = rel.modules;
        require(router.KEEPER_MODULE() == m.keeper, "DeployLib: keeper module");
        require(router.BUY_MODULE() == m.buy, "DeployLib: buy module");
        require(router.USER_MODULE() == m.user, "DeployLib: user module");
        require(router.VIEW_MODULE() == m.view_, "DeployLib: view module");
    }

    /// @notice Calldata for the ProxyAdmin (`adminOf(router)`): point the proxy at `rel`, calling `data` on it (empty
    ///         for none; a `reinitializer` function for a migration). What the upgrade timelock schedules.
    function upgradeCall(ProtectedBuyRouter router, Release memory rel, bytes memory data)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodeCall(
            ProxyAdmin.upgradeAndCall,
            (ITransparentUpgradeableProxy(address(router)), address(rel.implementation), data)
        );
    }
}
