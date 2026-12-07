// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {DeployLib} from "./DeployLib.sol";
import {SeedLib} from "./SeedLib.sol";
import {ProtectedBuyFactory} from "src/ProtectedBuyFactory.sol";
import {IProtectedBuyRouterTypes} from "src/interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool, ICollateralTracker} from "src/interfaces/IPanoptic.sol";
import {IWETH} from "src/interfaces/IWETH.sol";
import {MainnetAddresses as M} from "src/libraries/MainnetAddresses.sol";

/// @notice Local development on an anvil mainnet fork: deploys the factory (owned by the deployer, no timelock) with
///         three markets, sells puts on each router's grid so buys have seller liquidity, and funds a dev wallet:
///           USDC/WETH  buy ETH with USDC   (the main market)
///           WBTC/USDC  buy WBTC with USDC  (ERC-20 asset, asset = token0)
///           WBTC/WETH  buy WBTC with ETH   (WETH quote: paid and paid out in native ETH)
///         Panoptic's WBTC markets hold almost no collateral on mainnet, so their sellers come from here too.
/// @dev pnpm anvil:fork   (terminal 1)
///      pnpm dev:setup    (terminal 2; runs this with anvil's first unlocked account and writes frontend/.env.local)
///      Env: DEV_USER (default: anvil account #1), SELL_ETH_PER_STRIKE (default 50).
contract DevSetup is Script {
    function run() external returns (address factory, address router) {
        require(block.chainid == 31_337, "DevSetup: anvil only");
        address devUser = vm.envOr("DEV_USER", 0x70997970C51812dc3A010C7d01b50e0d17dc79C8);
        uint128 sellPerStrike = uint128(vm.envOr("SELL_ETH_PER_STRIKE", uint256(50)) * 1 ether);
        uint16[] memory floors = new uint16[](5);
        (floors[0], floors[1], floors[2], floors[3], floors[4]) = (8500, 8750, 9000, 9250, 9500);

        vm.startBroadcast();
        address deployer = msg.sender;
        IPanopticPool pp = IPanopticPool(M.PANOPTIC_POOL_USDC_WETH);
        require(pp.numberOfLegs(deployer) == 0, "DevSetup: seller already has positions, restart anvil first");

        // 1. factory + USDC/WETH
        DeployLib.Deployment memory d =
            DeployLib.deployMainnet(deployer, deployer, deployer, deployer, DeployLib.defaultParams());
        factory = address(d.factory);
        router = address(d.router);

        uint256 usdc = SeedLib.buyUsdc(IWETH(M.WETH), M.USDC, d.adapter, 600 ether, deployer);
        uint256 forUser = 50_000e6;
        IERC20(M.USDC).transfer(devUser, forUser);
        uint256 forBtcSellers = (usdc - forUser) / 2;
        _sell(
            pp,
            d.router.CT_QUOTE(),
            usdc - forUser - forBtcSellers,
            DeployLib.defaultParams(),
            floors,
            sellPerStrike,
            false
        );

        // 2. WBTC/USDC: bounties in satoshis, grid fitted to the 0.3% pool's tick spacing of 60
        IProtectedBuyRouterTypes.Params memory p = _wbtcParams();
        p.gridSpacing = 240;
        p.width = 16; // 960 ticks, the same ≈ 10% range
        DeployLib.Deployment memory btc = DeployLib.addMarket(
            d.factory,
            IPanopticPool(M.PANOPTIC_POOL_WBTC_USDC),
            IERC20(M.WBTC),
            DeployLib.config(deployer, deployer, deployer, p, 100_000)
        );
        _sell(IPanopticPool(M.PANOPTIC_POOL_WBTC_USDC), btc.router.CT_QUOTE(), forBtcSellers, p, floors, 0, true);

        // 3. WBTC/WETH: sellers post WETH
        IProtectedBuyRouterTypes.Params memory q = _wbtcParams();
        DeployLib.Deployment memory btcEth = DeployLib.addMarket(
            d.factory,
            IPanopticPool(M.PANOPTIC_POOL_WBTC_WETH),
            IERC20(M.WBTC),
            DeployLib.config(deployer, deployer, deployer, q, 100_000)
        );
        IWETH(M.WETH).deposit{value: 300 ether}();
        _sell(IPanopticPool(M.PANOPTIC_POOL_WBTC_WETH), btcEth.router.CT_QUOTE(), 300 ether, q, floors, 0, true);
        vm.stopBroadcast();

        console2.log("ProtectedBuyFactory", factory);
        console2.log("USDC/WETH router", router);
        console2.log("WBTC/USDC router", address(btc.router));
        console2.log("WBTC/WETH router", address(btcEth.router));
        console2.log("dev user", devUser, "USDC", forUser);
    }

    function _wbtcParams() internal pure returns (IProtectedBuyRouterTypes.Params memory p) {
        p = DeployLib.defaultParams();
        (p.keeperBounty, p.liquidationBounty) = (3000, 6000); // satoshis
    }

    function _sell(
        IPanopticPool pp,
        ICollateralTracker ctQuote,
        uint256 amount,
        IProtectedBuyRouterTypes.Params memory p,
        uint16[] memory floors,
        uint128 sizePerStrike,
        bool assetIsToken0
    ) internal {
        int24[] memory strikes = SeedLib.sellGridPuts(
            pp, ctQuote, msg.sender, amount, p.gridSpacing, p.width, floors, sizePerStrike, assetIsToken0
        );
        for (uint256 i; i < strikes.length && strikes[i] != 0; i++) {
            console2.log("sold puts at strike tick", strikes[i]);
        }
    }
}
