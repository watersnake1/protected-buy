// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {DeployLib} from "./DeployLib.sol";

/// @notice Deploys the Protected Buy Router on Ethereum mainnet, owned by a 48-hour TimelockController.
/// @dev Env: MULTISIG (timelock proposer/executor/canceller), GUARDIAN (may pause new entries; defaults to MULTISIG).
///      forge script script/Deploy.s.sol --rpc-url mainnet --account deployer --broadcast --verify
contract Deploy is Script {
    uint256 internal constant TIMELOCK_DELAY = 48 hours;

    function run() external returns (DeployLib.Deployment memory d, TimelockController timelock) {
        address multisig = vm.envAddress("MULTISIG");
        address guardian = vm.envOr("GUARDIAN", multisig);

        vm.startBroadcast();
        address[] memory roles = new address[](1);
        roles[0] = multisig;
        // admin = address(0): the timelock administers itself; role changes go through the delay too
        timelock = new TimelockController(TIMELOCK_DELAY, roles, roles, address(0));
        // the broadcaster owns the factory while it adds the first market, then hands it to the timelock
        d = DeployLib.deployMainnet(msg.sender, address(timelock), guardian, DeployLib.defaultParams());
        d.factory.setOwner(address(timelock));
        vm.stopBroadcast();

        console2.log("ProtectedBuyFactory", address(d.factory));
        console2.log("TimelockController", address(timelock));
        console2.log("ProtectedBuyRouter", address(d.router));
        console2.log("UserModule", d.userModule);
        console2.log("KeeperModule", d.keeperModule);
        console2.log("ViewModule", d.viewModule);
        console2.log("SwapAdapterV3Direct", address(d.adapter));
    }
}
