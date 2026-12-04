// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";

import {DeployLib} from "../DeployLib.sol";
import {ProtectedBuyFactory} from "src/ProtectedBuyFactory.sol";
import {IPanopticPool} from "src/interfaces/IPanoptic.sol";
import {IWETH} from "src/interfaces/IWETH.sol";
import {SepoliaAddresses as S} from "src/libraries/SepoliaAddresses.sol";

/// @notice Step 2 of the Sepolia deployment: the factory, and through it the USDC/WETH market's router (asset WETH)
///         behind a TimelockController, on the Panoptic market from step 1.
/// @dev Env: PANOPTIC_POOL (default: read from PANOPTIC_DEPLOYMENTS_FILE, deployments/sepolia-panoptic.json)
///           MULTISIG (timelock proposer/executor/canceller; default: the deployer)
///           GUARDIAN (may pause new entries; default: MULTISIG)
///           TIMELOCK_DELAY (seconds; default 1 hour on testnet, mainnet uses 48 hours)
///           FACTORY_OWNER (who may add markets; default: the deployer, so test markets need no timelock round)
///           DEPLOYMENTS_FILE (default deployments/sepolia-router.json)
///      forge script script/sepolia/DeployRouterSepolia.s.sol --rpc-url sepolia --account deployer --broadcast --verify
contract DeployRouterSepolia is Script {
    function run() external returns (DeployLib.Deployment memory d, TimelockController timelock) {
        require(block.chainid == S.CHAIN_ID, "DeployRouterSepolia: Sepolia only");
        address panopticPool = vm.envOr("PANOPTIC_POOL", address(0));
        if (panopticPool == address(0)) {
            string memory path = vm.envOr("PANOPTIC_DEPLOYMENTS_FILE", string("deployments/sepolia-panoptic.json"));
            panopticPool = vm.parseJsonAddress(vm.readFile(path), ".panopticPool");
        }
        uint256 delay = vm.envOr("TIMELOCK_DELAY", uint256(1 hours));

        vm.startBroadcast();
        address multisig = vm.envOr("MULTISIG", msg.sender);
        address guardian = vm.envOr("GUARDIAN", multisig);
        address factoryOwner = vm.envOr("FACTORY_OWNER", msg.sender);
        address[] memory roles = new address[](1);
        roles[0] = multisig;
        timelock = new TimelockController(delay, roles, roles, address(0));

        ProtectedBuyFactory factory = DeployLib.deployFactory(msg.sender, ISignatureTransfer(S.PERMIT2), IWETH(S.WETH));
        d = DeployLib.addMarket(
            factory,
            IPanopticPool(panopticPool),
            IERC20(S.WETH),
            DeployLib.config(address(timelock), guardian, DeployLib.defaultParams(), DeployLib.WETH_MAX_BOUNTY)
        );
        if (factoryOwner != msg.sender) factory.setOwner(factoryOwner);
        vm.stopBroadcast();

        string memory k = "router";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeAddress(k, "factory", address(factory));
        vm.serializeBytes32(k, "marketKey", d.key);
        vm.serializeAddress(k, "panopticPool", panopticPool);
        vm.serializeAddress(k, "timelock", address(timelock));
        vm.serializeAddress(k, "swapAdapter", address(d.adapter));
        vm.serializeAddress(k, "userModule", d.userModule);
        vm.serializeAddress(k, "keeperModule", d.keeperModule);
        vm.serializeAddress(k, "viewModule", d.viewModule);
        string memory json = vm.serializeAddress(k, "router", address(d.router));
        string memory out = vm.envOr("DEPLOYMENTS_FILE", string("deployments/sepolia-router.json"));
        vm.writeJson(json, out);

        console2.log("ProtectedBuyFactory", address(factory), "owner", factoryOwner);
        console2.log("ProtectedBuyRouter", address(d.router));
        console2.log("TimelockController", address(timelock), "delay (s)", delay);
        console2.log("written to", out);
    }
}
