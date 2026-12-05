// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {console2} from "forge-std/Script.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";
import {IUniswapV3Pool} from "univ3-core/interfaces/IUniswapV3Pool.sol";

import {DeployLib} from "./DeployLib.sol";
import {DeployScript} from "./DeployScript.sol";
import {ProtectedBuyRouter} from "src/ProtectedBuyRouter.sol";
import {IPanopticPool} from "src/interfaces/IPanoptic.sol";
import {IWETH} from "src/interfaces/IWETH.sol";

/// @notice Step 1 of a module upgrade: deploys the current modules for an existing router's market, then
///         - if the broadcaster is the router's upgrader itself (local dev): installs them at once;
///         - if the upgrader is a timelock: records the proposal (UPGRADE_FILE) with ready-made calldata for the
///           multisig, and with SCHEDULE=true also schedules it, which needs the broadcaster to be a proposer
///           (the deployer on Sepolia; on mainnet the Safe schedules, using `scheduleCalldata`).
///         Deploying modules changes nothing by itself. Run `pnpm check:layout` before any upgrade.
/// @dev Env: ROUTER (required), SALT (timelock operation salt, default 0: use a new one for each upgrade of a router),
///      SCHEDULE (default false), UPGRADE_FILE (default deployments/<chain>-upgrade.json on a real broadcast,
///      .fork.json otherwise). Step 2, after the delay: script/ExecuteUpgrade.s.sol, or `executeCalldata` from the
/// Safe. Mainnet:  ROUTER=0x... forge script script/UpgradeModules.s.sol --rpc-url mainnet --account deployer \
///                  --broadcast --verify
///      Upgrades that change state need a migration contract and their own `setModules` call; this script only
///      covers module replacements without one.
contract UpgradeModules is DeployScript {
    function run() external returns (DeployLib.Modules memory m, bytes memory data) {
        ProtectedBuyRouter router = ProtectedBuyRouter(payable(vm.envAddress("ROUTER")));
        bytes32 salt = vm.envOr("SALT", bytes32(0));
        bool schedule = vm.envOr("SCHEDULE", false);
        string memory out = _recordFile("UPGRADE_FILE", string.concat(_chainName(), "-upgrade"));
        address upgrader = router.upgrader();
        require(upgrader != address(0), "UpgradeModules: the router's modules are frozen");
        DeployLib.Venue memory venue = DeployLib.Venue({
            panopticPool: IPanopticPool(address(router.PANOPTIC_POOL())),
            swapPool: IUniswapV3Pool(address(0)), // not needed for modules
            permit2: ISignatureTransfer(address(router.PERMIT2())),
            weth: IWETH(address(router.WETH()))
        });

        vm.startBroadcast();
        address sender = msg.sender;
        bool direct = upgrader == sender;
        bool timelock = !direct && upgrader.code.length > 0;
        TimelockController tl = TimelockController(payable(upgrader));
        uint256 delay = timelock ? tl.getMinDelay() : 0;
        if (schedule) {
            require(timelock, "UpgradeModules: SCHEDULE needs a timelock upgrader");
            require(
                tl.hasRole(tl.PROPOSER_ROLE(), sender),
                "UpgradeModules: broadcaster is not a proposer; schedule from the multisig with scheduleCalldata"
            );
        }

        m = DeployLib.deployModules(venue);
        data = DeployLib.setModulesCall(m);
        if (direct) router.setModules(m.keeper, DeployLib.others(m), address(0), "");
        else if (schedule) tl.schedule(address(router), 0, data, bytes32(0), salt, delay);
        vm.stopBroadcast();

        if (direct) DeployLib.checkModules(router, m);
        bytes32 id = timelock ? tl.hashOperation(address(router), 0, data, bytes32(0), salt) : bytes32(0);

        string memory k = "upgrade";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeAddress(k, "router", address(router));
        vm.serializeAddress(k, "upgrader", upgrader);
        vm.serializeAddress(k, "keeperModule", m.keeper);
        vm.serializeAddress(k, "buyModule", m.buy);
        vm.serializeAddress(k, "userModule", m.user);
        vm.serializeAddress(k, "viewModule", m.view_);
        vm.serializeBytes(k, "setModulesData", data);
        vm.serializeBytes32(k, "salt", salt);
        vm.serializeUint(k, "delay", delay);
        vm.serializeBytes32(k, "operationId", id);
        vm.serializeBytes(
            k,
            "scheduleCalldata",
            timelock
                ? abi.encodeCall(TimelockController.schedule, (address(router), 0, data, bytes32(0), salt, delay))
                : bytes("")
        );
        vm.serializeBytes(
            k,
            "executeCalldata",
            timelock
                ? abi.encodeCall(TimelockController.execute, (address(router), 0, data, bytes32(0), salt))
                : bytes("")
        );
        vm.serializeUint(k, "readyAt", timelock && schedule ? tl.getTimestamp(id) : 0);
        vm.writeJson(vm.serializeBool(k, "executed", direct), out);

        console2.log("KeeperModule", m.keeper);
        console2.log("BuyModule", m.buy);
        console2.log("UserModule", m.user);
        console2.log("ViewModule", m.view_);
        if (direct) {
            console2.log("installed: the broadcaster is the router's upgrader");
        } else if (timelock) {
            console2.log("upgrader timelock", upgrader, "delay (s)", delay);
            if (schedule) console2.log("scheduled; executable from", tl.getTimestamp(id));
            else console2.log("not scheduled: send scheduleCalldata to the timelock from the multisig");
        } else {
            console2.log("upgrader is an account: it must call the router with setModulesData", upgrader);
        }
        console2.log("recorded in", out);
    }
}
