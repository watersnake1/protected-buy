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

/// @notice Shared deployment logic for the deploy script and the fork tests.
library DeployLib {
    struct Deployment {
        ProtectedBuyRouter router;
        SwapAdapterV3Direct adapter;
        address userModule;
        address keeperModule;
        address viewModule;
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

    function deployMainnet(address owner, address guardian, IProtectedBuyRouterTypes.Params memory params)
        internal
        returns (Deployment memory d)
    {
        IPanopticPool pp = IPanopticPool(M.PANOPTIC_POOL_USDC_WETH);
        ISignatureTransfer permit2 = ISignatureTransfer(M.PERMIT2);
        IWETH weth = IWETH(M.WETH);

        d.adapter = new SwapAdapterV3Direct(IUniswapV3Pool(M.V3_USDC_WETH_500));
        d.keeperModule = address(new KeeperModule(pp, permit2, weth));
        d.userModule = address(new UserModule(pp, permit2, weth, d.keeperModule));
        d.viewModule = address(new ViewModule(pp, permit2, weth, d.keeperModule));
        d.router = new ProtectedBuyRouter(
            pp, d.adapter, permit2, weth, owner, guardian, params, d.userModule, d.keeperModule, d.viewModule
        );
    }
}
