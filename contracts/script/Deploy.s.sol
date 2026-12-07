// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {console2} from "forge-std/Script.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {DeployLib} from "./DeployLib.sol";
import {DeployScript} from "./DeployScript.sol";

/// @notice Deploys the Protected Buy factory on Ethereum mainnet and, through it, the USDC/WETH market's router (an
///         OpenZeppelin TransparentUpgradeableProxy): parameters owned by a 48-hour TimelockController (which also
///         gets the factory), the proxy's ProxyAdmin (upgrades) by a separate 7-day one, so holders have a week to
///         exit before new code runs.
/// @dev Env: MULTISIG (proposer, executor and canceller of both timelocks; must be a contract such as a Safe, unless
///      ALLOW_EOA_MULTISIG=true), GUARDIAN (may pause new entries; defaults to MULTISIG), DEPLOYMENTS_FILE (default
///      deployments/mainnet.json on a real broadcast, deployments/mainnet.fork.json otherwise).
///      Rehearse (simulation only):  forge script script/Deploy.s.sol --rpc-url mainnet
///      Deploy:  forge script script/Deploy.s.sol --rpc-url mainnet --account deployer --broadcast --verify
///      Every transaction stays far below the 16.8M per-transaction gas cap (largest ≈ 5.9M).
contract Deploy is DeployScript {
    uint256 internal constant TIMELOCK_DELAY = 48 hours;
    uint256 internal constant UPGRADE_DELAY = 7 days;

    function run()
        external
        returns (DeployLib.Deployment memory d, TimelockController timelock, TimelockController upgradeTimelock)
    {
        // 31337: rehearsal on an anvil mainnet fork (pnpm anvil:fork)
        require(block.chainid == 1 || block.chainid == 31_337, "Deploy: mainnet only (Sepolia: script/sepolia/)");
        address multisig = vm.envAddress("MULTISIG");
        address guardian = vm.envOr("GUARDIAN", multisig);
        require(
            multisig.code.length > 0 || vm.envOr("ALLOW_EOA_MULTISIG", false),
            "Deploy: MULTISIG has no code; use a Safe (or set ALLOW_EOA_MULTISIG=true)"
        );
        string memory out = _recordFile("DEPLOYMENTS_FILE", "mainnet");

        vm.startBroadcast();
        address[] memory roles = new address[](1);
        roles[0] = multisig;
        // admin = address(0): each timelock administers itself; role changes go through its own delay
        timelock = new TimelockController(TIMELOCK_DELAY, roles, roles, address(0));
        upgradeTimelock = new TimelockController(UPGRADE_DELAY, roles, roles, address(0));
        // the broadcaster owns the factory while it adds the first market, then hands it to the timelock
        d = DeployLib.deployMainnet(
            msg.sender, address(timelock), guardian, address(upgradeTimelock), DeployLib.defaultParams()
        );
        d.factory.setOwner(address(timelock));
        vm.stopBroadcast();

        DeployLib.check(d, address(timelock), guardian, address(upgradeTimelock));
        require(d.factory.owner() == address(timelock), "Deploy: factory owner");
        require(timelock.getMinDelay() == TIMELOCK_DELAY && upgradeTimelock.getMinDelay() == UPGRADE_DELAY, "delays");
        require(upgradeTimelock.hasRole(upgradeTimelock.PROPOSER_ROLE(), multisig), "Deploy: upgrade proposer");

        string memory k = "mainnet";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeAddress(k, "multisig", multisig);
        vm.serializeAddress(k, "guardian", guardian);
        vm.serializeAddress(k, "timelock", address(timelock));
        vm.serializeAddress(k, "upgradeTimelock", address(upgradeTimelock));
        vm.serializeAddress(k, "factory", address(d.factory));
        vm.serializeBytes32(k, "marketKey", d.key);
        vm.serializeAddress(k, "swapAdapter", address(d.adapter));
        vm.serializeAddress(k, "proxyAdmin", address(d.proxyAdmin));
        vm.serializeAddress(k, "implementation", address(d.implementation));
        vm.serializeAddress(k, "keeperModule", d.modules.keeper);
        vm.serializeAddress(k, "buyModule", d.modules.buy);
        vm.serializeAddress(k, "userModule", d.modules.user);
        vm.serializeAddress(k, "viewModule", d.modules.view_);
        vm.writeJson(vm.serializeAddress(k, "router", address(d.router)), out);

        console2.log("ProtectedBuyFactory", address(d.factory));
        console2.log("TimelockController (params, 48h)", address(timelock));
        console2.log("TimelockController (upgrades: owns the ProxyAdmin, 7d)", address(upgradeTimelock));
        console2.log("ProtectedBuyRouter (proxy)", address(d.router));
        console2.log("ProxyAdmin", address(d.proxyAdmin));
        console2.log("implementation", address(d.implementation));
        console2.log("KeeperModule", d.modules.keeper);
        console2.log("BuyModule", d.modules.buy);
        console2.log("UserModule", d.modules.user);
        console2.log("ViewModule", d.modules.view_);
        console2.log("SwapAdapterV3Direct", address(d.adapter));
        console2.log("recorded in", out);
    }
}
