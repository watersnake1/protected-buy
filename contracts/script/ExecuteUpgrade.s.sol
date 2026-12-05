// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {console2} from "forge-std/Script.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";

import {DeployLib} from "./DeployLib.sol";
import {DeployScript} from "./DeployScript.sol";
import {ProtectedBuyRouter} from "src/ProtectedBuyRouter.sol";

/// @notice Step 2 of a module upgrade (step 1: script/UpgradeModules.s.sol): once the upgrader timelock's delay has
///         passed, executes the recorded proposal (the broadcaster needs the executor role: the deployer on Sepolia),
///         or, if the multisig already executed it, only checks it. Then checks that the router routes to the new
///         modules, and with DEPLOYMENTS_FILE set, records them there.
/// @dev Env: UPGRADE_FILE (default deployments/<chain>-upgrade.json), DEPLOYMENTS_FILE (optional: the router's
///      deployment record to update, e.g. deployments/mainnet.json or deployments/sepolia-router.json).
///      Mainnet, after the Safe executed it (a simulation is enough; set DEPLOYMENTS_FILE to record the modules):
///        DEPLOYMENTS_FILE=deployments/mainnet.json forge script script/ExecuteUpgrade.s.sol --rpc-url mainnet
contract ExecuteUpgrade is DeployScript {
    function run() external {
        string memory file = vm.envOr("UPGRADE_FILE", string.concat("deployments/", _chainName(), "-upgrade.json"));
        string memory json = vm.readFile(file);
        ProtectedBuyRouter router = ProtectedBuyRouter(payable(vm.parseJsonAddress(json, ".router")));
        TimelockController tl = TimelockController(payable(vm.parseJsonAddress(json, ".upgrader")));
        bytes memory data = vm.parseJsonBytes(json, ".setModulesData");
        bytes32 salt = vm.parseJsonBytes32(json, ".salt");
        DeployLib.Modules memory m = DeployLib.Modules({
            keeper: vm.parseJsonAddress(json, ".keeperModule"),
            buy: vm.parseJsonAddress(json, ".buyModule"),
            user: vm.parseJsonAddress(json, ".userModule"),
            view_: vm.parseJsonAddress(json, ".viewModule")
        });
        require(router.upgrader() == address(tl), "ExecuteUpgrade: the router's upgrader changed");
        bytes32 id = tl.hashOperation(address(router), 0, data, bytes32(0), salt);

        if (tl.isOperationDone(id)) {
            console2.log("already executed");
        } else {
            require(tl.isOperationPending(id), "ExecuteUpgrade: not scheduled (UpgradeModules with SCHEDULE=true)");
            if (!tl.isOperationReady(id)) {
                console2.log("executable from", tl.getTimestamp(id), "now", block.timestamp);
                revert("ExecuteUpgrade: the timelock delay has not passed");
            }
            vm.broadcast();
            tl.execute(address(router), 0, data, bytes32(0), salt);
        }
        DeployLib.checkModules(router, m);
        console2.log("router", address(router), "routes to the new modules");

        string memory record = vm.envOr("DEPLOYMENTS_FILE", string(""));
        if (bytes(record).length > 0) {
            vm.writeJson(_quoted(m.keeper), record, ".keeperModule");
            vm.writeJson(_quoted(m.buy), record, ".buyModule");
            vm.writeJson(_quoted(m.user), record, ".userModule");
            vm.writeJson(_quoted(m.view_), record, ".viewModule");
            console2.log("recorded in", record);
        }
    }

    function _quoted(address a) internal pure returns (string memory) {
        return string.concat('"', vm.toString(a), '"');
    }
}
