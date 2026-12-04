// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {SeedLib} from "../SeedLib.sol";
import {IProtectedBuyRouter} from "src/interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool, ICollateralTracker} from "src/interfaces/IPanoptic.sol";
import {ISwapAdapter} from "src/interfaces/ISwapAdapter.sol";
import {IWETH} from "src/interfaces/IWETH.sol";
import {SepoliaAddresses as S} from "src/libraries/SepoliaAddresses.sol";

/// @notice Optional step 3: give the Sepolia router seller liquidity. Swaps some Sepolia ETH for test USDC, sells
///         puts on the router's grid strikes (85–95% floors) and can send test USDC to a wallet for trying buys.
/// @dev The broadcasting account becomes the put seller and must not already hold positions in the pool.
///      Env: ROUTER (default: read from deployments/sepolia-router.json)
///           SEED_ETH (wei of Sepolia ETH to swap for USDC; default 1 ether)
///           SELL_ETH_PER_STRIKE (wei of puts per strike; default: sized from the USDC bought, see SeedLib)
///           TEST_WALLET, TEST_WALLET_USDC (optional: send this much test USDC, 6 decimals, to TEST_WALLET)
///      forge script script/sepolia/SeedSepolia.s.sol --rpc-url sepolia --account deployer --broadcast
contract SeedSepolia is Script {
    function run() external {
        require(block.chainid == S.CHAIN_ID, "SeedSepolia: Sepolia only");
        address routerAddr = vm.envOr("ROUTER", address(0));
        if (routerAddr == address(0)) {
            routerAddr = vm.parseJsonAddress(vm.readFile("deployments/sepolia-router.json"), ".router");
        }
        IProtectedBuyRouter router = IProtectedBuyRouter(routerAddr);
        IPanopticPool pp = IPanopticPool(router.PANOPTIC_POOL());
        uint256 seedEth = vm.envOr("SEED_ETH", uint256(1 ether));
        uint128 sizePerStrike = uint128(vm.envOr("SELL_ETH_PER_STRIKE", uint256(0)));
        address testWallet = vm.envOr("TEST_WALLET", address(0));
        uint256 testWalletUsdc = vm.envOr("TEST_WALLET_USDC", uint256(0));

        uint16[] memory floors = new uint16[](5);
        (floors[0], floors[1], floors[2], floors[3], floors[4]) = (8500, 8750, 9000, 9250, 9500);
        IProtectedBuyRouter.Params memory params = router.params();

        vm.startBroadcast();
        address seller = msg.sender;
        require(pp.numberOfLegs(seller) == 0, "SeedSepolia: seller already has positions; use a fresh account");
        uint256 usdc = SeedLib.buyUsdc(IWETH(S.WETH), S.USDC, ISwapAdapter(router.swapAdapter()), seedEth, seller);
        if (testWallet != address(0) && testWalletUsdc > 0) {
            require(testWalletUsdc < usdc, "SeedSepolia: TEST_WALLET_USDC exceeds the USDC bought");
            IERC20(S.USDC).transfer(testWallet, testWalletUsdc);
            usdc -= testWalletUsdc;
        }
        int24[] memory strikes = SeedLib.sellGridPuts(
            pp,
            ICollateralTracker(router.CT_QUOTE()),
            seller,
            usdc,
            params.gridSpacing,
            params.width,
            floors,
            sizePerStrike,
            false
        );
        vm.stopBroadcast();

        console2.log("seller collateral (USDC, 6 dp)", usdc);
        for (uint256 i; i < strikes.length && strikes[i] != 0; i++) {
            console2.log("sold puts at strike tick", strikes[i]);
        }
    }
}
