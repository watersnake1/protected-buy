// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";
import {IUniswapV3Pool} from "univ3-core/interfaces/IUniswapV3Pool.sol";

import {ProtectedBuyRouter} from "src/ProtectedBuyRouter.sol";
import {BuyModule} from "src/router/BuyModule.sol";
import {UserModule} from "src/router/UserModule.sol";
import {KeeperModule} from "src/router/KeeperModule.sol";
import {ViewModule} from "src/router/ViewModule.sol";
import {SwapAdapterV3Direct} from "src/adapters/SwapAdapterV3Direct.sol";
import {IProtectedBuyRouter, IProtectedBuyRouterTypes, IRouterModule} from "src/interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool} from "src/interfaces/IPanoptic.sol";
import {IWETH} from "src/interfaces/IWETH.sol";
import {MainnetAddresses as M} from "src/libraries/MainnetAddresses.sol";

/// @notice Shared deployment logic for the deploy scripts and the fork tests.
library DeployLib {
    struct Deployment {
        ProtectedBuyRouter router;
        SwapAdapterV3Direct adapter;
        Modules modules;
    }

    /// @notice One set of router modules, built for one market.
    struct Modules {
        address keeper;
        address buy;
        address user;
        address view_;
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

    /// @notice Deploy the swap adapter, the modules and the router for `venue`.
    function deploy(
        Venue memory venue,
        address owner,
        address guardian,
        address upgrader,
        IProtectedBuyRouterTypes.Params memory params
    ) internal returns (Deployment memory d) {
        d.adapter = new SwapAdapterV3Direct(venue.swapPool);
        d.modules = deployModules(venue);
        d.router = new ProtectedBuyRouter(
            ProtectedBuyRouter.Init({
                panopticPool: venue.panopticPool,
                adapter: d.adapter,
                permit2: venue.permit2,
                weth: venue.weth,
                owner: owner,
                guardian: guardian,
                upgrader: upgrader,
                params: params,
                keeperModule: d.modules.keeper,
                modules: others(d.modules)
            })
        );
    }

    /// @notice A fresh set of the current modules for `venue`: for a new router, or to upgrade an existing one.
    function deployModules(Venue memory venue) internal returns (Modules memory m) {
        m.keeper = address(new KeeperModule(venue.panopticPool, venue.permit2, venue.weth));
        m.buy = address(new BuyModule(venue.panopticPool, venue.permit2, venue.weth));
        m.user = address(new UserModule(venue.panopticPool, venue.permit2, venue.weth));
        m.view_ = address(new ViewModule(venue.panopticPool, venue.permit2, venue.weth));
    }

    /// @notice The modules other than the keeper, in the order `setModules` takes them.
    function others(Modules memory m) internal pure returns (address[] memory list) {
        list = new address[](3);
        (list[0], list[1], list[2]) = (m.buy, m.user, m.view_);
    }

    /// @notice Revert unless `d.router` is wired as intended: roles, and every module serving its functions.
    function check(Deployment memory d, address owner, address guardian, address upgrader) internal view {
        ProtectedBuyRouter r = d.router;
        require(r.owner() == owner, "DeployLib: owner");
        require(r.guardian() == guardian, "DeployLib: guardian");
        require(r.upgrader() == upgrader, "DeployLib: upgrader");
        require(address(r.swapAdapter()) == address(d.adapter), "DeployLib: swap adapter");
        checkModules(r, d.modules);
    }

    /// @notice Revert unless `router` routes to exactly the modules `m` (after a deployment or an upgrade).
    function checkModules(ProtectedBuyRouter router, Modules memory m) internal view {
        require(router.keeperModule() == m.keeper, "DeployLib: keeper module");
        address[4] memory mods = [m.keeper, m.buy, m.user, m.view_];
        uint256 total;
        for (uint256 i; i < 4; i++) {
            bytes4[] memory sels = IRouterModule(mods[i]).routedSelectors();
            for (uint256 j; j < sels.length; j++) {
                require(router.moduleOf(sels[j]) == mods[i], "DeployLib: route");
            }
            total += sels.length;
        }
        (bytes4[] memory routed,) = router.routes();
        require(routed.length == total, "DeployLib: extra routes");
    }

    /// @notice Calldata of the router's `setModules` for `m`, with no migration: what the upgrader timelock schedules.
    function setModulesCall(Modules memory m) internal pure returns (bytes memory) {
        return abi.encodeCall(IProtectedBuyRouter.setModules, (m.keeper, others(m), address(0), ""));
    }
}
