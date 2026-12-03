// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";
import {IUniswapV3Pool} from "univ3-core/interfaces/IUniswapV3Pool.sol";

import {DeployLib} from "../DeployLib.sol";
import {IPanopticPool} from "src/interfaces/IPanoptic.sol";
import {IWETH} from "src/interfaces/IWETH.sol";
import {SepoliaAddresses as S} from "src/libraries/SepoliaAddresses.sol";

/// @notice Step 2 of the Sepolia deployment: the router behind a TimelockController, on the Panoptic market from step
/// 1. @dev Env: PANOPTIC_POOL (default: read from PANOPTIC_DEPLOYMENTS_FILE, deployments/sepolia-panoptic.json)
///           MULTISIG (timelock proposer/executor/canceller; default: the deployer)
///           GUARDIAN (may pause new entries; default: MULTISIG)
///           TIMELOCK_DELAY (seconds; default 1 hour on testnet, mainnet uses 48 hours)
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
        address[] memory roles = new address[](1);
        roles[0] = multisig;
        timelock = new TimelockController(delay, roles, roles, address(0));
        DeployLib.Venue memory venue = DeployLib.Venue({
            panopticPool: IPanopticPool(panopticPool),
            swapPool: IUniswapV3Pool(S.V3_USDC_WETH_500),
            permit2: ISignatureTransfer(S.PERMIT2),
            weth: IWETH(S.WETH)
        });
        d = DeployLib.deploy(venue, address(timelock), guardian, DeployLib.defaultParams());
        vm.stopBroadcast();

        string memory k = "router";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeAddress(k, "panopticPool", panopticPool);
        vm.serializeAddress(k, "timelock", address(timelock));
        vm.serializeAddress(k, "swapAdapter", address(d.adapter));
        vm.serializeAddress(k, "userModule", d.userModule);
        vm.serializeAddress(k, "keeperModule", d.keeperModule);
        vm.serializeAddress(k, "viewModule", d.viewModule);
        string memory json = vm.serializeAddress(k, "router", address(d.router));
        string memory out = vm.envOr("DEPLOYMENTS_FILE", string("deployments/sepolia-router.json"));
        vm.writeJson(json, out);

        console2.log("ProtectedBuyRouter", address(d.router));
        console2.log("TimelockController", address(timelock), "delay (s)", delay);
        console2.log("written to", out);
    }
}
