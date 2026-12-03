// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";
import {IUniswapV3Pool} from "univ3-core/interfaces/IUniswapV3Pool.sol";

import {ProtectedBuyRouter} from "src/ProtectedBuyRouter.sol";
import {UserModule} from "src/router/UserModule.sol";
import {KeeperModule} from "src/router/KeeperModule.sol";
import {ViewModule} from "src/router/ViewModule.sol";
import {SwapAdapterV3Direct} from "src/adapters/SwapAdapterV3Direct.sol";
import {IProtectedBuyRouterTypes} from "src/interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool} from "src/interfaces/IPanoptic.sol";
import {IWETH} from "src/interfaces/IWETH.sol";
import {MainnetAddresses as M} from "src/libraries/MainnetAddresses.sol";

/// @notice Shared deployment logic for the deploy scripts and the fork tests.
library DeployLib {
    struct Deployment {
        ProtectedBuyRouter router;
        SwapAdapterV3Direct adapter;
        address userModule;
        address keeperModule;
        address viewModule;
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

    function deployMainnet(address owner, address guardian, IProtectedBuyRouterTypes.Params memory params)
        internal
        returns (Deployment memory)
    {
        return deploy(mainnetVenue(), owner, guardian, params);
    }

    /// @notice Deploy the swap adapter, the three modules and the router for `venue`.
    function deploy(Venue memory venue, address owner, address guardian, IProtectedBuyRouterTypes.Params memory params)
        internal
        returns (Deployment memory d)
    {
        d.adapter = new SwapAdapterV3Direct(venue.swapPool);
        d.keeperModule = address(new KeeperModule(venue.panopticPool, venue.permit2, venue.weth));
        d.userModule = address(new UserModule(venue.panopticPool, venue.permit2, venue.weth, d.keeperModule));
        d.viewModule = address(new ViewModule(venue.panopticPool, venue.permit2, venue.weth, d.keeperModule));
        d.router = new ProtectedBuyRouter(
            venue.panopticPool,
            d.adapter,
            venue.permit2,
            venue.weth,
            owner,
            guardian,
            params,
            d.userModule,
            d.keeperModule,
            d.viewModule
        );
    }
}
