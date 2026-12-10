// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {console2} from "forge-std/Script.sol";
import {IUniswapV3Factory} from "univ3-core/interfaces/IUniswapV3Factory.sol";

import {DeployScript} from "../DeployScript.sol";
import {PanopticDeployLib} from "../PanopticDeployLib.sol";
import {BaseAddresses as B} from "src/libraries/BaseAddresses.sol";

/// @notice Rehearsal only: Panoptic V2 core and a market on Base's v3 WETH/USDC 5 bps pool, on a local anvil fork of
///         Base, so that `DeployBase.s.sol` has a market to deploy the router on. Panoptic V2 is not on Base, and it is
///         BUSL-1.1: this never runs against Base itself.
/// @dev pnpm anvil:fork:base   (anvil forked from BASE_RPC_URL, chain id 31337, port 8547)
///      forge script script/base/DeployPanopticBaseFork.s.sol --rpc-url http://127.0.0.1:8547 --broadcast \
///        --unlocked --sender <anvil account>
///      Records deployments/base-panoptic.fork.json (DEPLOYMENTS_FILE overrides).
contract DeployPanopticBaseFork is DeployScript {
    function run() external returns (PanopticDeployLib.Deployment memory d) {
        require(block.chainid == 31_337 && B.WETH.code.length > 0, "DeployPanopticBaseFork: local Base fork only");

        vm.startBroadcast();
        d = PanopticDeployLib.deployV3(IUniswapV3Factory(B.V3_FACTORY), msg.sender, B.WETH, B.USDC, 500);
        vm.stopBroadcast();

        string memory k = "panoptic";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeAddress(k, "sfpm", d.sfpm);
        vm.serializeAddress(k, "riskEngineProxy", d.riskEngineProxy);
        vm.serializeAddress(k, "factory", d.factory);
        string memory json = vm.serializeAddress(k, "panopticPool", d.panopticPool);
        string memory path = vm.envOr("DEPLOYMENTS_FILE", string("deployments/base-panoptic.fork.json"));
        vm.writeJson(json, path);
        console2.log("PanopticPool (WETH/USDC 5 bps, v3, fork only)", d.panopticPool);
        console2.log("written to", path);
    }
}
