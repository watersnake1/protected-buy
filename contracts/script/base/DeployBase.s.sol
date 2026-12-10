// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {console2} from "forge-std/Script.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";

import {DeployLib} from "../DeployLib.sol";
import {DeployScript} from "../DeployScript.sol";
import {IPanopticPool} from "src/interfaces/IPanoptic.sol";
import {IWETH} from "src/interfaces/IWETH.sol";
import {BaseAddresses as B} from "src/libraries/BaseAddresses.sol";

/// @notice Deploys the Protected Buy factory on Base and, through it, the router for the WETH/USDC market (asset WETH,
///         quote USDC) on a Panoptic V2 market on Base's v3 WETH/USDC 5 bps pool. Same governance as mainnet:
///         parameters owned by a 48-hour TimelockController (which also gets the factory), the router's ProxyAdmin
///         by a separate 7-day one.
/// @dev Panoptic V2 is not deployed on Base yet, so PANOPTIC_POOL is required and checked: it must be a Panoptic market
///      on B.V3_WETH_USDC_500. Rehearse on a local fork first (README, "Deploying to Base").
///      Env: PANOPTIC_POOL (or PANOPTIC_DEPLOYMENTS_FILE, a record with `.panopticPool`)
///           MULTISIG (proposer, executor and canceller of both timelocks; must be a contract such as a Safe, unless
///           ALLOW_EOA_MULTISIG=true), GUARDIAN (may pause new entries; default MULTISIG)
///           DEPLOYMENTS_FILE (default deployments/base.json on a real broadcast, deployments/base.fork.json otherwise)
///      Simulate: forge script script/base/DeployBase.s.sol --rpc-url base
///      Deploy:   forge script script/base/DeployBase.s.sol --rpc-url base --account deployer --broadcast --verify
contract DeployBase is DeployScript {
    uint256 internal constant TIMELOCK_DELAY = 48 hours;
    uint256 internal constant UPGRADE_DELAY = 7 days;

    function run()
        external
        returns (DeployLib.Deployment memory d, TimelockController timelock, TimelockController upgradeTimelock)
    {
        // 31337: rehearsal on an anvil fork of Base (pnpm anvil:fork:base); Base's WETH predeploy tells it apart
        require(
            block.chainid == B.CHAIN_ID || (block.chainid == 31_337 && B.WETH.code.length > 0), "DeployBase: Base only"
        );
        IPanopticPool pp = IPanopticPool(_panopticPool());
        _checkMarket(pp);
        address multisig = vm.envAddress("MULTISIG");
        address guardian = vm.envOr("GUARDIAN", multisig);
        require(
            multisig.code.length > 0 || vm.envOr("ALLOW_EOA_MULTISIG", false),
            "DeployBase: MULTISIG has no code; use a Safe (or set ALLOW_EOA_MULTISIG=true)"
        );
        string memory out = _recordFile("DEPLOYMENTS_FILE", "base");

        vm.startBroadcast();
        address[] memory roles = new address[](1);
        roles[0] = multisig;
        // admin = address(0): each timelock administers itself; role changes go through its own delay
        timelock = new TimelockController(TIMELOCK_DELAY, roles, roles, address(0));
        upgradeTimelock = new TimelockController(UPGRADE_DELAY, roles, roles, address(0));
        // the broadcaster owns the factory while it adds the first market, then hands it to the timelock
        d.factory = DeployLib.deployFactory(msg.sender, ISignatureTransfer(B.PERMIT2), IWETH(B.WETH));
        d = DeployLib.addMarket(
            d.factory,
            pp,
            IERC20(B.WETH),
            DeployLib.config(
                address(timelock),
                guardian,
                address(upgradeTimelock),
                DeployLib.defaultParams(),
                DeployLib.WETH_MAX_BOUNTY
            )
        );
        d.factory.setOwner(address(timelock));
        vm.stopBroadcast();

        DeployLib.check(d, address(timelock), guardian, address(upgradeTimelock));
        require(d.factory.owner() == address(timelock), "DeployBase: factory owner");
        require(timelock.getMinDelay() == TIMELOCK_DELAY && upgradeTimelock.getMinDelay() == UPGRADE_DELAY, "delays");
        require(d.router.ASSET_IS_TOKEN0(), "DeployBase: expected WETH as token0");

        string memory k = "base";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeAddress(k, "multisig", multisig);
        vm.serializeAddress(k, "guardian", guardian);
        vm.serializeAddress(k, "timelock", address(timelock));
        vm.serializeAddress(k, "upgradeTimelock", address(upgradeTimelock));
        vm.serializeAddress(k, "factory", address(d.factory));
        vm.serializeBytes32(k, "marketKey", d.key);
        vm.serializeAddress(k, "panopticPool", address(pp));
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
        console2.log("recorded in", out);
    }

    function _panopticPool() internal view returns (address pp) {
        pp = vm.envOr("PANOPTIC_POOL", address(0));
        if (pp != address(0)) return pp;
        string memory path = vm.envOr("PANOPTIC_DEPLOYMENTS_FILE", string(""));
        require(bytes(path).length > 0, "DeployBase: set PANOPTIC_POOL (Panoptic V2 is not deployed on Base yet)");
        pp = vm.parseJsonAddress(vm.readFile(path), ".panopticPool");
    }

    /// @dev A Panoptic V2 market on Base's v3 WETH/USDC 5 bps pool (the factory checks the rest: tokens, v3 pool key).
    function _checkMarket(IPanopticPool pp) internal view {
        require(address(pp).code.length > 0, "DeployBase: PANOPTIC_POOL has no code");
        bytes memory key = pp.poolKey();
        require(
            key.length == 32 && abi.decode(key, (address)) == B.V3_WETH_USDC_500,
            "DeployBase: PANOPTIC_POOL is not a market on the v3 WETH/USDC 5 bps pool"
        );
    }
}
