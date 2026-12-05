// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {DeployLib} from "./DeployLib.sol";

/// @notice Deploys the Protected Buy Router on Ethereum mainnet: parameters owned by a 48-hour TimelockController,
///         module upgrades by a separate 7-day one, so holders have a week to exit before new code runs.
/// @dev Env: MULTISIG (proposer/executor/canceller of both timelocks), GUARDIAN (may pause new entries; defaults to
///      MULTISIG).
///      forge script script/Deploy.s.sol --rpc-url mainnet --account deployer --broadcast --verify
contract Deploy is Script {
    uint256 internal constant TIMELOCK_DELAY = 48 hours;
    uint256 internal constant UPGRADE_DELAY = 7 days;

    function run()
        external
        returns (DeployLib.Deployment memory d, TimelockController timelock, TimelockController upgradeTimelock)
    {
        address multisig = vm.envAddress("MULTISIG");
        address guardian = vm.envOr("GUARDIAN", multisig);

        vm.startBroadcast();
        address[] memory roles = new address[](1);
        roles[0] = multisig;
        // admin = address(0): the timelock administers itself; role changes go through the delay too
        timelock = new TimelockController(TIMELOCK_DELAY, roles, roles, address(0));
        upgradeTimelock = new TimelockController(UPGRADE_DELAY, roles, roles, address(0));
        d = DeployLib.deployMainnet(address(timelock), guardian, address(upgradeTimelock), DeployLib.defaultParams());
        vm.stopBroadcast();

        console2.log("TimelockController (params, 48h)", address(timelock));
        console2.log("TimelockController (upgrades, 7d)", address(upgradeTimelock));
        console2.log("ProtectedBuyRouter", address(d.router));
        console2.log("KeeperModule", d.modules.keeper);
        console2.log("BuyModule", d.modules.buy);
        console2.log("UserModule", d.modules.user);
        console2.log("ViewModule", d.modules.view_);
        console2.log("SwapAdapterV3Direct", address(d.adapter));
    }
}
