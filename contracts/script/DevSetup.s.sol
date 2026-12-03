// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {TokenId} from "panoptic/types/TokenId.sol";

import {DeployLib} from "./DeployLib.sol";
import {IPanopticPool, ICollateralTracker} from "src/interfaces/IPanoptic.sol";
import {IWETH} from "src/interfaces/IWETH.sol";
import {BucketLib} from "src/libraries/BucketLib.sol";
import {MainnetAddresses as M} from "src/libraries/MainnetAddresses.sol";

/// @notice Local development on an anvil mainnet fork: deploys the router (owned by the deployer, no timelock), sells
///         puts on the router's grid so buys have seller liquidity, and funds a dev wallet with USDC.
/// @dev pnpm anvil:fork   (terminal 1)
///      pnpm dev:setup    (terminal 2; runs this with anvil's first unlocked account and writes frontend/.env.local)
///      Env: DEV_USER (default: anvil account #1), SELL_ETH_PER_STRIKE (default 50).
contract DevSetup is Script {
    IPanopticPool internal constant PP = IPanopticPool(M.PANOPTIC_POOL_USDC_WETH);
    uint16[5] internal FLOORS = [8500, 8750, 9000, 9250, 9500];

    function run() external returns (address router) {
        require(block.chainid == 31_337, "DevSetup: anvil only");
        address devUser = vm.envOr("DEV_USER", 0x70997970C51812dc3A010C7d01b50e0d17dc79C8);
        uint128 sellPerStrike = uint128(vm.envOr("SELL_ETH_PER_STRIKE", uint256(50)) * 1 ether);

        vm.startBroadcast();
        address deployer = msg.sender;
        require(PP.numberOfLegs(deployer) == 0, "DevSetup: seller already has positions, restart anvil first");
        DeployLib.Deployment memory d = DeployLib.deployMainnet(deployer, deployer, DeployLib.defaultParams());
        router = address(d.router);

        // USDC for the seller's collateral and the dev wallet: wrap ETH and sell it on the v3 pool
        IWETH weth = IWETH(M.WETH);
        IERC20 usdc = IERC20(M.USDC);
        weth.deposit{value: 300 ether}();
        IERC20(M.WETH).approve(address(d.adapter), 300 ether);
        d.adapter.swapExactIn(M.WETH, M.USDC, 300 ether, 0, deployer);
        uint256 forUser = 50_000e6;
        usdc.transfer(devUser, forUser);

        // the deployer sells puts on the grid strikes the router uses for common floors
        ICollateralTracker ctUsdc = ICollateralTracker(M.PANOPTIC_CT_USDC);
        uint256 collateral = usdc.balanceOf(deployer);
        usdc.approve(address(ctUsdc), collateral);
        ctUsdc.deposit(collateral, deployer);

        int24 tick = PP.getCurrentTick();
        int24 grid = DeployLib.defaultParams().gridSpacing;
        int24 width = DeployLib.defaultParams().width;
        TokenId[] memory list = new TokenId[](FLOORS.length);
        uint256 n;
        for (uint256 i; i < FLOORS.length; i++) {
            int24 strike = BucketLib.snap(tick + BucketLib.tickOffsetForBps(FLOORS[i], false), grid);
            if (!BucketLib.isOutOfTheMoney(strike, BucketLib.halfRange(width, PP.tickSpacing()), tick, false)) {
                continue;
            }
            TokenId t = TokenId.wrap(uint256(PP.poolId())).addLeg(0, 1, 1, 0, 0, 0, strike, width);
            bool dup;
            for (uint256 j; j < n; j++) {
                if (TokenId.unwrap(list[j]) == TokenId.unwrap(t)) dup = true;
            }
            if (dup) continue;
            list[n++] = t;
            TokenId[] memory ops = new TokenId[](1);
            ops[0] = t;
            TokenId[] memory fin = new TokenId[](n);
            for (uint256 j; j < n; j++) {
                fin[j] = list[j];
            }
            uint128[] memory sizes = new uint128[](1);
            sizes[0] = sellPerStrike;
            int24[3][] memory lim = new int24[3][](1);
            lim[0] = [int24(-887_272), int24(887_272), int24(8_388_607)];
            PP.dispatch(ops, fin, sizes, lim, false, 0);
            console2.log("sold puts at strike tick", strike);
        }
        vm.stopBroadcast();

        console2.log("ProtectedBuyRouter", router);
        console2.log("dev user", devUser, "USDC", forUser);
    }
}
