// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {console2} from "forge-std/Script.sol";
import {DeployScript} from "../DeployScript.sol";
import {IUniswapV3Factory} from "univ3-core/interfaces/IUniswapV3Factory.sol";

import {PanopticFactoryV3} from "panoptic/PanopticFactoryV3.sol";
import {PanopticPoolV2} from "panoptic/PanopticPool.sol";
import {CollateralTrackerV2} from "panoptic/CollateralTracker.sol";
import {RiskEngineV2} from "panoptic/RiskEngine.sol";
import {RiskEngineProxy} from "panoptic/RiskEngineProxy.sol";
import {BuilderFactory, BuilderWallet} from "panoptic/Builder.sol";
import {PanopticGuardian} from "panoptic/PanopticGuardian.sol";
import {SemiFungiblePositionManagerV3} from "panoptic/SemiFungiblePositionManagerV3.sol";
import {ISemiFungiblePositionManager} from "panoptic/interfaces/ISemiFungiblePositionManager.sol";
import {IRiskEngine} from "panoptic/interfaces/IRiskEngine.sol";
import {RiskEngineParameters} from "panoptic/types/RiskEngineParameters.sol";
import {Pointer} from "panoptic/types/Pointer.sol";

import {SepoliaAddresses as S} from "src/libraries/SepoliaAddresses.sol";

/// @notice Step 1 of the Sepolia deployment: Panoptic V2 core for Uniswap v3 pools, and a Panoptic market on the
///         Sepolia v3 USDC/WETH 5 bps pool for the router to hedge on (Panoptic has no usable v3 market there).
/// @dev Mirrors Panoptic's own DeployProtocol / build-config-v3 for the v3 side, with mainnet's live blue-chip risk
///      parameters. The factory's NFT artwork metadata is left empty (it only affects tokenURI).
///      Panoptic V2 is BUSL-1.1: this deploys it on a testnet for testing only.
///      This script must not import the router: Panoptic compiles without via-IR, the router needs it.
///
///      Env: PANOPTIC_ADMIN (guardian admin, treasurer and risk-engine proxy owner; default: the deployer)
///           DEPLOYMENTS_FILE (default deployments/sepolia-panoptic.json; .fork.json when not broadcasting to Sepolia)
///      forge script script/sepolia/DeployPanopticSepolia.s.sol --rpc-url sepolia --account deployer --broadcast
/// --verify
contract DeployPanopticSepolia is DeployScript {
    struct Out {
        address sfpm;
        address guardian;
        address builderFactory;
        address riskEngine;
        address riskEngineProxy;
        address collateralReference;
        address poolReference;
        address factory;
        address panopticPool;
        address ctUsdc;
        address ctWeth;
    }

    function run() external returns (Out memory o) {
        require(block.chainid == S.CHAIN_ID, "DeployPanopticSepolia: Sepolia only");

        vm.startBroadcast();
        address admin = vm.envOr("PANOPTIC_ADMIN", msg.sender);
        IUniswapV3Factory v3Factory = IUniswapV3Factory(S.V3_FACTORY);

        // same constructor arguments as Panoptic's mainnet v3 deployment (build-config-v3.json)
        SemiFungiblePositionManagerV3 sfpm = new SemiFungiblePositionManagerV3(v3Factory, 2100 ether, 10_000);
        PanopticGuardian guardian = new PanopticGuardian(admin, admin);
        BuilderFactory builderFactory = new BuilderFactory(address(guardian));
        bytes32 builderInitCodeHash =
            keccak256(abi.encodePacked(type(BuilderWallet).creationCode, abi.encode(address(builderFactory))));
        RiskEngineV2 riskEngine =
            new RiskEngineV2(address(guardian), address(builderFactory), builderInitCodeHash, _blueChipMainnet());
        RiskEngineProxy proxy = new RiskEngineProxy(address(riskEngine), admin);
        CollateralTrackerV2 collateralReference = new CollateralTrackerV2();
        PanopticPoolV2 poolReference = new PanopticPoolV2(ISemiFungiblePositionManager(address(sfpm)));
        PanopticFactoryV3 factory = new PanopticFactoryV3(
            sfpm,
            v3Factory,
            address(poolReference),
            address(collateralReference),
            new bytes32[](0),
            new uint256[][](0),
            new Pointer[][](0)
        );
        PanopticPoolV2 pool = factory.deployNewPool(S.USDC, S.WETH, 500, IRiskEngine(address(proxy)), 0);
        vm.stopBroadcast();

        o = Out({
            sfpm: address(sfpm),
            guardian: address(guardian),
            builderFactory: address(builderFactory),
            riskEngine: address(riskEngine),
            riskEngineProxy: address(proxy),
            collateralReference: address(collateralReference),
            poolReference: address(poolReference),
            factory: address(factory),
            panopticPool: address(pool),
            ctUsdc: address(pool.collateralToken0()),
            ctWeth: address(pool.collateralToken1())
        });
        require(o.ctUsdc != address(0) && pool.collateralToken0().asset() == S.USDC, "unexpected token order");
        _write(o);
    }

    /// @dev Mainnet's live blue-chip tier (lib/panoptic-v2-core/build-config-RiskEngine.json).
    function _blueChipMainnet() internal pure returns (RiskEngineParameters memory) {
        return RiskEngineParameters({
            crossBuffer0: 9_000_000,
            crossBuffer1: 9_000_000,
            emaPeriods: uint96(60 + (120 << 24) + (240 << 48) + (960 << 72)),
            maxTicksDelta: 724,
            maxClampDelta: 149,
            maxTwapDeltaDispatch: 513,
            maxSpread: 90_000,
            bpDecreaseBuffer: 10_750_000,
            sellerCollateralRatio: 2_000_000,
            buyerCollateralRatio: 100_000,
            maintMarginRate: 1_000_000,
            loanMarginDivisor: 4,
            forceExerciseCost: 5_000_000,
            targetPoolUtil: 6_666_667,
            saturatedPoolUtil: 9_000_000,
            maxOpenLegs: 26,
            maxBonus: 2_000_000,
            notionalFee: 3,
            premiumFee: 750,
            protocolSplit: 5000,
            builderSplit: 4000,
            minRateAtTarget: 0.02 ether / int256(365 days)
        });
    }

    function _write(Out memory o) internal {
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
        vm.serializeAddress(k, "ctUsdc", o.ctUsdc);
        vm.serializeAddress(k, "ctWeth", o.ctWeth);
        string memory json = vm.serializeAddress(k, "panopticPool", o.panopticPool);
        string memory path = _recordFile("DEPLOYMENTS_FILE", "sepolia-panoptic");
        vm.writeJson(json, path);
        console2.log("PanopticPool (USDC/WETH 5 bps, v3)", o.panopticPool);
        console2.log("written to", path);
    }
}
