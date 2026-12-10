// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {console2} from "forge-std/Script.sol";
import {DeployScript} from "../DeployScript.sol";
import {IUniswapV3Factory} from "univ3-core/interfaces/IUniswapV3Factory.sol";
import {ICollateralTracker} from "src/interfaces/IPanoptic.sol";

import {PanopticDeployLib} from "../PanopticDeployLib.sol";
import {SepoliaAddresses as S} from "src/libraries/SepoliaAddresses.sol";

/// @notice Step 1 of the Sepolia deployment: Panoptic V2 core for Uniswap v3 pools, and a Panoptic market on the
///         Sepolia v3 USDC/WETH 5 bps pool for the router to hedge on (Panoptic has no usable v3 market there).
/// @dev The deployment itself is `PanopticDeployLib.deployV3` (shared with the Base fork rehearsal).
///      Panoptic V2 is BUSL-1.1: this deploys it on a testnet for testing only.
///      This script must not import the router: Panoptic compiles without via-IR, the router needs it.
///
///      Env: PANOPTIC_ADMIN (guardian admin, treasurer and risk-engine proxy owner; default: the deployer)
///           DEPLOYMENTS_FILE (default deployments/sepolia-panoptic.json; .fork.json when not broadcasting to Sepolia)
///      forge script script/sepolia/DeployPanopticSepolia.s.sol --rpc-url sepolia --account deployer --broadcast
/// --verify
contract DeployPanopticSepolia is DeployScript {
    function run() external returns (PanopticDeployLib.Deployment memory d) {
        require(block.chainid == S.CHAIN_ID, "DeployPanopticSepolia: Sepolia only");

        vm.startBroadcast();
        address admin = vm.envOr("PANOPTIC_ADMIN", msg.sender);
        d = PanopticDeployLib.deployV3(IUniswapV3Factory(S.V3_FACTORY), admin, S.USDC, S.WETH, 500);
        vm.stopBroadcast();

        require(d.ct0 != address(0) && ICollateralTracker(d.ct0).asset() == S.USDC, "unexpected token order");
        _write(d);
    }

    function _write(PanopticDeployLib.Deployment memory o) internal {
        string memory k = "panoptic";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeAddress(k, "sfpm", o.sfpm);
        vm.serializeAddress(k, "guardian", o.guardian);
        vm.serializeAddress(k, "builderFactory", o.builderFactory);
        vm.serializeAddress(k, "riskEngine", o.riskEngine);
        vm.serializeAddress(k, "riskEngineProxy", o.riskEngineProxy);
        vm.serializeAddress(k, "collateralReference", o.collateralReference);
        vm.serializeAddress(k, "poolReference", o.poolReference);
        vm.serializeAddress(k, "factory", o.factory);
        vm.serializeAddress(k, "ctUsdc", o.ct0);
        vm.serializeAddress(k, "ctWeth", o.ct1);
        string memory json = vm.serializeAddress(k, "panopticPool", o.panopticPool);
        string memory path = _recordFile("DEPLOYMENTS_FILE", "sepolia-panoptic");
        vm.writeJson(json, path);
        console2.log("PanopticPool (USDC/WETH 5 bps, v3)", o.panopticPool);
        console2.log("written to", path);
    }
}
