// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {DeployLib} from "./DeployLib.sol";
import {SeedLib} from "./SeedLib.sol";
import {IPanopticPool, ICollateralTracker} from "src/interfaces/IPanoptic.sol";
import {IWETH} from "src/interfaces/IWETH.sol";
import {MainnetAddresses as M} from "src/libraries/MainnetAddresses.sol";

/// @notice Local development on an anvil mainnet fork: deploys the router (owned by the deployer, no timelock), sells
///         puts on the router's grid so buys have seller liquidity, and funds a dev wallet with USDC.
/// @dev pnpm anvil:fork   (terminal 1)
///      pnpm dev:setup    (terminal 2; runs this with anvil's first unlocked account and writes frontend/.env.local)
///      Env: DEV_USER (default: anvil account #1), SELL_ETH_PER_STRIKE (default 50).
contract DevSetup is Script {
    function run() external returns (address router) {
        require(block.chainid == 31_337, "DevSetup: anvil only");
        address devUser = vm.envOr("DEV_USER", 0x70997970C51812dc3A010C7d01b50e0d17dc79C8);
        uint128 sellPerStrike = uint128(vm.envOr("SELL_ETH_PER_STRIKE", uint256(50)) * 1 ether);
        IPanopticPool pp = IPanopticPool(M.PANOPTIC_POOL_USDC_WETH);
        uint16[] memory floors = new uint16[](5);
        (floors[0], floors[1], floors[2], floors[3], floors[4]) = (8500, 8750, 9000, 9250, 9500);

        vm.startBroadcast();
        address deployer = msg.sender;
        require(pp.numberOfLegs(deployer) == 0, "DevSetup: seller already has positions, restart anvil first");
        DeployLib.Deployment memory d = DeployLib.deployMainnet(deployer, deployer, deployer, DeployLib.defaultParams());
        router = address(d.router);

        // USDC for the seller's collateral and the dev wallet: wrap ETH and sell it on the v3 pool
        uint256 usdc = SeedLib.buyUsdc(IWETH(M.WETH), M.USDC, d.adapter, 300 ether, deployer);
        uint256 forUser = 50_000e6;
        IERC20(M.USDC).transfer(devUser, forUser);
        int24[] memory strikes = SeedLib.sellGridPuts(
            pp,
            ICollateralTracker(M.PANOPTIC_CT_USDC),
            deployer,
            usdc - forUser,
            DeployLib.defaultParams().gridSpacing,
            DeployLib.defaultParams().width,
            floors,
            sellPerStrike,
            false
        );
        vm.stopBroadcast();

        for (uint256 i; i < strikes.length && strikes[i] != 0; i++) {
            console2.log("sold puts at strike tick", strikes[i]);
        }
        console2.log("ProtectedBuyRouter", router);
        console2.log("dev user", devUser, "USDC", forUser);
    }
}
