// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";
import {IUniswapV3Pool} from "univ3-core/interfaces/IUniswapV3Pool.sol";

import {DeployLib} from "./DeployLib.sol";
import {IProtectedBuyRouter} from "src/interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool} from "src/interfaces/IPanoptic.sol";
import {IWETH} from "src/interfaces/IWETH.sol";

/// @notice Step 1 of a module upgrade: deploys the current modules for an existing router's market and prints the
///         proposal for the router's upgrader timelock. Deploying modules changes nothing; the router only uses them
///         once the timelock executes `setModules` after its delay (7 days on mainnet).
/// @dev Env: ROUTER (the router to upgrade), SALT (timelock operation salt; default 0).
///      forge script script/UpgradeModules.s.sol --rpc-url mainnet --account deployer --broadcast --verify
///      Then, from the multisig: call `schedule` on the upgrader timelock with the printed arguments; after the delay,
///      `execute` with the same target, value, data, predecessor and salt.
///      Upgrades that change storage need a migration contract: pass it to `setModules` instead of address(0).
contract UpgradeModules is Script {
    function run() external returns (DeployLib.Modules memory m, bytes memory data) {
        IProtectedBuyRouter router = IProtectedBuyRouter(vm.envAddress("ROUTER"));
        bytes32 salt = vm.envOr("SALT", bytes32(0));
        DeployLib.Venue memory venue = DeployLib.Venue({
            panopticPool: IPanopticPool(router.PANOPTIC_POOL()),
            swapPool: IUniswapV3Pool(address(0)), // not needed for modules
            permit2: ISignatureTransfer(router.PERMIT2()),
            weth: IWETH(router.WETH())
        });

        vm.startBroadcast();
        m = DeployLib.deployModules(venue);
        vm.stopBroadcast();
        data = DeployLib.setModulesCall(m);

        console2.log("KeeperModule", m.keeper);
        console2.log("BuyModule", m.buy);
        console2.log("UserModule", m.user);
        console2.log("ViewModule", m.view_);
        address upgrader = router.upgrader();
        console2.log("upgrader timelock", upgrader);
        console2.log("schedule(target, value, data, predecessor, salt, delay):");
        console2.log("  target", address(router));
        console2.log("  value  0");
        console2.log("  data");
        console2.logBytes(data);
        console2.log("  predecessor 0x0");
        console2.log("  salt");
        console2.logBytes32(salt);
        if (upgrader.code.length > 0) {
            console2.log("  delay", TimelockController(payable(upgrader)).getMinDelay());
        }
    }
}
