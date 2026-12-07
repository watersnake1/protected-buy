// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC1967Utils} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Utils.sol";
import {ProxyAdmin} from "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
import {ITransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";

import {ProtectedBuyFactory} from "src/ProtectedBuyFactory.sol";
import {ProtectedBuyRouter} from "src/ProtectedBuyRouter.sol";
import {BuyModule} from "src/router/BuyModule.sol";
import {UserModule} from "src/router/UserModule.sol";
import {KeeperModule} from "src/router/KeeperModule.sol";
import {ViewModule} from "src/router/ViewModule.sol";
import {IProtectedBuyRouter, IProtectedBuyRouterTypes} from "src/interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool} from "src/interfaces/IPanoptic.sol";
import {ISwapAdapter} from "src/interfaces/ISwapAdapter.sol";
import {IWETH} from "src/interfaces/IWETH.sol";
import {MainnetAddresses as M} from "src/libraries/MainnetAddresses.sol";

/// @notice Shared deployment logic for the deploy scripts and the fork tests: the factory, markets built through it,
///         and releases (modules and implementation) to upgrade a market's router with.
/// @dev Under vm.startBroadcast every external call below is its own transaction, sent by the broadcaster, which
///      must own the factory while it adds markets (hand ownership to the timelock afterwards with `setOwner`).
library DeployLib {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    /// @notice Bounty cap for markets whose asset is WETH.
    uint96 internal constant WETH_MAX_BOUNTY = 0.05 ether;

    /// @notice A market's router: a TransparentUpgradeableProxy (`router`, the address users and Panoptic see) in
    ///         front of an implementation and its modules, and the ProxyAdmin the proxy created.
    struct Deployment {
        ProtectedBuyFactory factory;
        bytes32 key;
        ProtectedBuyRouter router;
        ProxyAdmin proxyAdmin;
        ISwapAdapter adapter;
        ProtectedBuyRouter implementation;
        ProtectedBuyRouter.Modules modules;
    }

    /// @notice One version of the router's code for one market: an implementation and the modules it forwards to.
    struct Release {
        ProtectedBuyRouter implementation;
        ProtectedBuyRouter.Modules modules;
    }

    /// @notice What a release is built for: the immutables every module and the implementation carry.
    struct Venue {
        IPanopticPool panopticPool;
        IERC20 asset;
        ISignatureTransfer permit2;
        IWETH weth;
        uint96 maxBounty;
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

    // ------------------------------------------------------------------ factory and markets

    /// @notice keccak256 of the creation code the factory accepts, in stage order.
    function codeHashes() internal pure returns (bytes32[5] memory h) {
        h[0] = keccak256(type(KeeperModule).creationCode);
        h[1] = keccak256(type(BuyModule).creationCode);
        h[2] = keccak256(type(UserModule).creationCode);
        h[3] = keccak256(type(ViewModule).creationCode);
        h[4] = keccak256(type(ProtectedBuyRouter).creationCode);
    }

    function deployFactory(address owner, ISignatureTransfer permit2, IWETH weth)
        internal
        returns (ProtectedBuyFactory)
    {
        return new ProtectedBuyFactory(owner, permit2, weth, codeHashes());
    }

    function config(
        address owner,
        address guardian,
        address upgrader,
        IProtectedBuyRouterTypes.Params memory params,
        uint96 maxBounty
    ) internal pure returns (ProtectedBuyFactory.Config memory) {
        return ProtectedBuyFactory.Config({
            owner: owner, guardian: guardian, upgrader: upgrader, params: params, maxBounty: maxBounty
        });
    }

    /// @notice Create a market on `factory` and deploy its contracts (six transactions). The caller must own the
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
        factory.deployNext(d.key, type(BuyModule).creationCode);
        factory.deployNext(d.key, type(UserModule).creationCode);
        factory.deployNext(d.key, type(ViewModule).creationCode);
        factory.deployNext(d.key, type(ProtectedBuyRouter).creationCode);
        ProtectedBuyFactory.Market memory m = factory.getMarket(d.key);
        d.router = ProtectedBuyRouter(payable(m.router));
        d.proxyAdmin = ProxyAdmin(adminOf(m.router));
        d.adapter = m.adapter;
        d.implementation = ProtectedBuyRouter(payable(m.implementation));
        d.modules = ProtectedBuyRouter.Modules({
            keeper: m.keeperModule, buy: m.buyModule, user: m.userModule, view_: m.viewModule
        });
    }

    /// @notice A new factory owned by `deployer`, with the mainnet USDC/WETH market (asset WETH).
    function deployMainnet(
        address deployer,
        address owner,
        address guardian,
        address upgrader,
        IProtectedBuyRouterTypes.Params memory params
    ) internal returns (Deployment memory) {
        ProtectedBuyFactory f = deployFactory(deployer, ISignatureTransfer(M.PERMIT2), IWETH(M.WETH));
        return addMarket(
            f,
            IPanopticPool(M.PANOPTIC_POOL_USDC_WETH),
            IERC20(M.WETH),
            config(owner, guardian, upgrader, params, WETH_MAX_BOUNTY)
        );
    }

    // ------------------------------------------------------------------ releases (upgrades)

    /// @notice Fresh modules and an implementation for `venue`, to upgrade a market's router with. The
    ///         implementation's constructor checks the modules.
    function deployRelease(Venue memory venue) internal returns (Release memory r) {
        ProtectedBuyRouter.Modules memory m;
        m.keeper = address(new KeeperModule(venue.panopticPool, venue.asset, venue.permit2, venue.weth));
        m.buy = address(new BuyModule(venue.panopticPool, venue.asset, venue.permit2, venue.weth, m.keeper));
        m.user = address(new UserModule(venue.panopticPool, venue.asset, venue.permit2, venue.weth, m.keeper));
        m.view_ = address(new ViewModule(venue.panopticPool, venue.asset, venue.permit2, venue.weth, m.keeper));
        r.modules = m;
        r.implementation =
            new ProtectedBuyRouter(venue.panopticPool, venue.asset, venue.permit2, venue.weth, venue.maxBounty, m);
    }

    /// @notice The market of a live router, to build a release for it.
    function venueOf(ProtectedBuyRouter router) internal view returns (Venue memory) {
        return Venue({
            panopticPool: IPanopticPool(address(router.PANOPTIC_POOL())),
            asset: router.ASSET(),
            permit2: ISignatureTransfer(address(router.PERMIT2())),
            weth: IWETH(address(router.WETH())),
            maxBounty: router.MAX_BOUNTY()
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
