// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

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
import {Pointer} from "panoptic/types/Pointer.sol";

import {PanopticParams} from "./PanopticParams.sol";

/// @notice Deploys Panoptic V2 core for Uniswap v3 pools and one market, for chains where Panoptic has no usable v3
///         market (Sepolia, local Base forks). Mirrors Panoptic's own DeployProtocol / build-config-v3 for the v3 side,
///         with mainnet's live blue-chip risk parameters; the factory's NFT artwork metadata is left empty (it only
///         affects tokenURI).
/// @dev Panoptic V2 is BUSL-1.1: for testnets and local forks only. Must not be imported together with the router:
///      Panoptic compiles without via-IR, the router needs it.
library PanopticDeployLib {
    struct Deployment {
        address sfpm;
        address guardian;
        address builderFactory;
        address riskEngine;
        address riskEngineProxy;
        address collateralReference;
        address poolReference;
        address factory;
        address panopticPool;
        address ct0; // collateral tracker of the pool's token0
        address ct1;
    }

    /// @notice Deploy the core and a market on the `fee` v3 pool of `tokenA`/`tokenB` (either order). `admin` becomes
    ///         guardian admin, treasurer and risk-engine proxy owner. Every call is a transaction of the broadcaster.
    function deployV3(IUniswapV3Factory v3Factory, address admin, address tokenA, address tokenB, uint24 fee)
        internal
        returns (Deployment memory d)
    {
        // same constructor arguments as Panoptic's mainnet v3 deployment (build-config-v3.json)
        SemiFungiblePositionManagerV3 sfpm = new SemiFungiblePositionManagerV3(v3Factory, 2100 ether, 10_000);
        PanopticGuardian guardian = new PanopticGuardian(admin, admin);
        BuilderFactory builderFactory = new BuilderFactory(address(guardian));
        bytes32 builderInitCodeHash =
            keccak256(abi.encodePacked(type(BuilderWallet).creationCode, abi.encode(address(builderFactory))));
        RiskEngineV2 riskEngine = new RiskEngineV2(
            address(guardian), address(builderFactory), builderInitCodeHash, PanopticParams.blueChipMainnet()
        );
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
        PanopticPoolV2 pool = factory.deployNewPool(tokenA, tokenB, fee, IRiskEngine(address(proxy)), 0);

        d = Deployment({
            sfpm: address(sfpm),
            guardian: address(guardian),
            builderFactory: address(builderFactory),
            riskEngine: address(riskEngine),
            riskEngineProxy: address(proxy),
            collateralReference: address(collateralReference),
            poolReference: address(poolReference),
            factory: address(factory),
            panopticPool: address(pool),
            ct0: address(pool.collateralToken0()),
            ct1: address(pool.collateralToken1())
        });
    }
}
