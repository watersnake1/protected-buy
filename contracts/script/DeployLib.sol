// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";

import {ProtectedBuyFactory} from "src/ProtectedBuyFactory.sol";
import {ProtectedBuyRouter} from "src/ProtectedBuyRouter.sol";
import {UserModule} from "src/router/UserModule.sol";
import {KeeperModule} from "src/router/KeeperModule.sol";
import {ViewModule} from "src/router/ViewModule.sol";
import {IProtectedBuyRouterTypes} from "src/interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool} from "src/interfaces/IPanoptic.sol";
import {ISwapAdapter} from "src/interfaces/ISwapAdapter.sol";
import {IWETH} from "src/interfaces/IWETH.sol";
import {MainnetAddresses as M} from "src/libraries/MainnetAddresses.sol";

/// @notice Shared deployment logic for the deploy scripts and the fork tests: the factory, and markets built through
/// it. @dev Under vm.startBroadcast every external call below is its own transaction, sent by the broadcaster, which
/// must
///      own the factory while it adds markets (hand ownership to the timelock afterwards with `setOwner`).
library DeployLib {
    /// @notice Bounty cap for markets whose asset is WETH.
    uint96 internal constant WETH_MAX_BOUNTY = 0.05 ether;

    struct Deployment {
        ProtectedBuyFactory factory;
        bytes32 key;
        ProtectedBuyRouter router;
        ISwapAdapter adapter;
        address userModule;
        address keeperModule;
        address viewModule;
    }

    /// @notice Spec §3 defaults, with bounties in WETH. Other assets need their own bounty amounts.
    function defaultParams() internal pure returns (IProtectedBuyRouterTypes.Params memory) {
        return IProtectedBuyRouterTypes.Params({
            minReserveBps: 200,
            maxReserveBps: 2000,
            quoteReserveShareBps: 5000,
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

    /// @notice keccak256 of the creation code the factory accepts, in stage order.
    function codeHashes() internal pure returns (bytes32[4] memory h) {
        h[0] = keccak256(type(KeeperModule).creationCode);
        h[1] = keccak256(type(UserModule).creationCode);
        h[2] = keccak256(type(ViewModule).creationCode);
        h[3] = keccak256(type(ProtectedBuyRouter).creationCode);
    }

    function deployFactory(address owner, ISignatureTransfer permit2, IWETH weth)
        internal
        returns (ProtectedBuyFactory)
    {
        return new ProtectedBuyFactory(owner, permit2, weth, codeHashes());
    }

    function config(address owner, address guardian, IProtectedBuyRouterTypes.Params memory params, uint96 maxBounty)
        internal
        pure
        returns (ProtectedBuyFactory.Config memory)
    {
        return ProtectedBuyFactory.Config({owner: owner, guardian: guardian, params: params, maxBounty: maxBounty});
    }

    /// @notice Create a market on `factory` and deploy its four contracts (five transactions). The caller must own the
    ///         factory.
    function addMarket(
        ProtectedBuyFactory factory,
        IPanopticPool panopticPool,
        IERC20 asset,
        ProtectedBuyFactory.Config memory c
    ) internal returns (Deployment memory d) {
        d.factory = factory;
        d.key = factory.createMarket(panopticPool, asset, c);
        factory.deployNext(d.key, type(KeeperModule).creationCode);
        factory.deployNext(d.key, type(UserModule).creationCode);
        factory.deployNext(d.key, type(ViewModule).creationCode);
        factory.deployNext(d.key, type(ProtectedBuyRouter).creationCode);
        ProtectedBuyFactory.Market memory m = factory.getMarket(d.key);
        d.router = ProtectedBuyRouter(payable(m.router));
        d.adapter = m.adapter;
        d.userModule = m.userModule;
        d.keeperModule = m.keeperModule;
        d.viewModule = m.viewModule;
    }

    /// @notice A new factory owned by `deployer`, with the mainnet USDC/WETH market (asset WETH).
    function deployMainnet(
        address deployer,
        address owner,
        address guardian,
        IProtectedBuyRouterTypes.Params memory params
    ) internal returns (Deployment memory) {
        ProtectedBuyFactory f = deployFactory(deployer, ISignatureTransfer(M.PERMIT2), IWETH(M.WETH));
        return addMarket(
            f,
            IPanopticPool(M.PANOPTIC_POOL_USDC_WETH),
            IERC20(M.WETH),
            config(owner, guardian, params, WETH_MAX_BOUNTY)
        );
    }
}
