// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {SeedLib} from "../SeedLib.sol";
import {IProtectedBuyRouter} from "src/interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool, ICollateralTracker} from "src/interfaces/IPanoptic.sol";
import {ISwapAdapter} from "src/interfaces/ISwapAdapter.sol";
import {IWETH} from "src/interfaces/IWETH.sol";
import {BaseAddresses as B} from "src/libraries/BaseAddresses.sol";

/// @notice Local development on an anvil fork of Base, after DeployPanopticBaseFork and DeployBase: swaps fork ETH for
///         USDC on Base's WETH/USDC pool, sends some to a dev wallet and sells puts on the router's grid strikes
///         (85–95% floors) with the rest, so buys have seller liquidity. `pnpm dev:setup:base` runs all three.
/// @dev The broadcasting account becomes the put seller and must hold no positions in the market.
///      Base's WETH/USDC pool is much shallower than mainnet's: the default swap (60 ETH) moves its price by about 2%,
///      and Panoptic's TWAP takes a while to follow larger moves.
///      Env: ROUTER (default: deployments/base.fork.json), SEED_ETH (default 60 ether), DEV_USER (default anvil
///      account #1), DEV_USER_USDC (default 20,000 USDC).
contract SeedBaseFork is Script {
    function run() external {
        require(block.chainid == 31_337 && B.WETH.code.length > 0, "SeedBaseFork: local Base fork only");
        address routerAddr = vm.envOr("ROUTER", address(0));
        if (routerAddr == address(0)) {
            routerAddr = vm.parseJsonAddress(vm.readFile("deployments/base.fork.json"), ".router");
        }
        IProtectedBuyRouter router = IProtectedBuyRouter(routerAddr);
        IPanopticPool pp = IPanopticPool(router.PANOPTIC_POOL());
        uint256 seedEth = vm.envOr("SEED_ETH", uint256(60 ether));
        address devUser = vm.envOr("DEV_USER", 0x70997970C51812dc3A010C7d01b50e0d17dc79C8);
        uint256 devUsdc = vm.envOr("DEV_USER_USDC", uint256(20_000e6));
        uint16[] memory floors = new uint16[](5);
        (floors[0], floors[1], floors[2], floors[3], floors[4]) = (8500, 8750, 9000, 9250, 9500);
        IProtectedBuyRouter.Params memory params = router.params();

        vm.startBroadcast();
        address seller = msg.sender;
        require(pp.numberOfLegs(seller) == 0, "SeedBaseFork: seller already has positions; restart the fork");
        uint256 usdc = SeedLib.buyUsdc(IWETH(B.WETH), B.USDC, ISwapAdapter(router.swapAdapter()), seedEth, seller);
        require(devUsdc < usdc, "SeedBaseFork: DEV_USER_USDC exceeds the USDC bought");
        IERC20(B.USDC).transfer(devUser, devUsdc);
        int24[] memory strikes = SeedLib.sellGridPuts(
            pp,
            ICollateralTracker(router.CT_QUOTE()),
            seller,
            usdc - devUsdc,
            params.gridSpacing,
            params.width,
            floors,
            0,
            router.ASSET_IS_TOKEN0()
        );
        vm.stopBroadcast();

        for (uint256 i; i < strikes.length && strikes[i] != 0; i++) {
            console2.log("sold puts at strike tick", strikes[i]);
        }
        console2.log("dev user", devUser, "USDC", devUsdc);
    }
}
