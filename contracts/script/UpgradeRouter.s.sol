// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {console2} from "forge-std/Script.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {ProxyAdmin} from "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
import {ITransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";

import {DeployLib} from "./DeployLib.sol";
import {DeployScript} from "./DeployScript.sol";
import {ProtectedBuyRouter} from "src/ProtectedBuyRouter.sol";

/// @notice Step 1 of a router upgrade: deploys a new release (modules and implementation) for an existing router's
///         market, then, depending on who owns the router's ProxyAdmin:
///         - the broadcaster itself (local dev): upgrades at once (`ProxyAdmin.upgradeAndCall`);
///         - a timelock: records the proposal (UPGRADE_FILE) with ready-made calldata for the multisig, and with
///           SCHEDULE=true also schedules it, which needs the broadcaster to be a proposer (the deployer on Sepolia;
///           on mainnet the Safe schedules, using `scheduleCalldata`).
///         Deploying a release changes nothing by itself. Run `pnpm check:layout` before any upgrade.
/// @dev Env: ROUTER (required: the proxy), SALT (timelock operation salt, default 0: use a new one for each upgrade
///      of a router), SCHEDULE (default false), UPGRADE_FILE (default deployments/<chain>-upgrade.json on a real
///      broadcast, .fork.json otherwise). Step 2, after the delay: script/ExecuteUpgrade.s.sol, or `executeCalldata`
///      from the Safe.
///      Mainnet:  ROUTER=0x... forge script script/UpgradeRouter.s.sol --rpc-url mainnet --account deployer \
///                  --broadcast --verify
///      An upgrade that must change state needs a `reinitializer` function on the new implementation, called through
///      `upgradeAndCall`'s data; this script covers upgrades without one.
contract UpgradeRouter is DeployScript {
    function run() external returns (DeployLib.Release memory rel) {
        ProtectedBuyRouter router = ProtectedBuyRouter(payable(vm.envAddress("ROUTER")));
        bytes32 salt = vm.envOr("SALT", bytes32(0));
        bool schedule = vm.envOr("SCHEDULE", false);
        string memory out = _recordFile("UPGRADE_FILE", string.concat(_chainName(), "-upgrade"));
        ProxyAdmin admin = ProxyAdmin(DeployLib.adminOf(address(router)));
        require(address(admin).code.length > 0, "UpgradeRouter: ROUTER is not a TransparentUpgradeableProxy");
        address upgrader = admin.owner();
        require(upgrader != address(0), "UpgradeRouter: the router is frozen (ProxyAdmin ownership renounced)");

        vm.startBroadcast();
        address sender = msg.sender;
        bool direct = upgrader == sender;
        bool timelock = !direct && upgrader.code.length > 0;
        TimelockController tl = TimelockController(payable(upgrader));
        uint256 delay = timelock ? tl.getMinDelay() : 0;
        if (schedule) {
            require(timelock, "UpgradeRouter: SCHEDULE needs a timelock upgrader");
            require(
                tl.hasRole(tl.PROPOSER_ROLE(), sender),
                "UpgradeRouter: broadcaster is not a proposer; schedule from the multisig with scheduleCalldata"
            );
        }

        rel = DeployLib.deployRelease(DeployLib.venueOf(router));
        bytes memory data = DeployLib.upgradeCall(router, rel, "");
        if (direct) {
            admin.upgradeAndCall(ITransparentUpgradeableProxy(address(router)), address(rel.implementation), "");
        } else if (schedule) {
            tl.schedule(address(admin), 0, data, bytes32(0), salt, delay);
        }
        vm.stopBroadcast();

        if (direct) DeployLib.checkRelease(router, rel);
        bytes32 id = timelock ? tl.hashOperation(address(admin), 0, data, bytes32(0), salt) : bytes32(0);

        string memory k = "upgrade";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeAddress(k, "router", address(router));
        vm.serializeAddress(k, "proxyAdmin", address(admin));
        vm.serializeAddress(k, "upgrader", upgrader);
        vm.serializeAddress(k, "implementation", address(rel.implementation));
        vm.serializeAddress(k, "keeperModule", rel.modules.keeper);
        vm.serializeAddress(k, "buyModule", rel.modules.buy);
        vm.serializeAddress(k, "userModule", rel.modules.user);
        vm.serializeAddress(k, "viewModule", rel.modules.view_);
        vm.serializeBytes(k, "upgradeData", data); // call to proxyAdmin
        vm.serializeBytes32(k, "salt", salt);
        vm.serializeUint(k, "delay", delay);
        vm.serializeBytes32(k, "operationId", id);
        vm.serializeBytes(
            k,
            "scheduleCalldata",
            timelock
                ? abi.encodeCall(TimelockController.schedule, (address(admin), 0, data, bytes32(0), salt, delay))
                : bytes("")
        );
        vm.serializeBytes(
            k,
            "executeCalldata",
            timelock
                ? abi.encodeCall(TimelockController.execute, (address(admin), 0, data, bytes32(0), salt))
                : bytes("")
        );
        vm.serializeUint(k, "readyAt", timelock && schedule ? tl.getTimestamp(id) : 0);
        vm.writeJson(vm.serializeBool(k, "executed", direct), out);

        console2.log("ProtectedBuyRouter implementation", address(rel.implementation));
        console2.log("KeeperModule", rel.modules.keeper);
        console2.log("BuyModule", rel.modules.buy);
        console2.log("UserModule", rel.modules.user);
        console2.log("ViewModule", rel.modules.view_);
        if (direct) {
            console2.log("upgraded: the broadcaster owns the router's ProxyAdmin");
        } else if (timelock) {
            console2.log("upgrade timelock", upgrader, "delay (s)", delay);
            if (schedule) console2.log("scheduled; executable from", tl.getTimestamp(id));
            else console2.log("not scheduled: send scheduleCalldata to the timelock from the multisig");
        } else {
            console2.log("ProxyAdmin owner is an account: it must call the ProxyAdmin with upgradeData", upgrader);
        }
        console2.log("recorded in", out);
    }
}
