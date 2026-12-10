// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";
import {RiskEngineParameters} from "panoptic/types/RiskEngineParameters.sol";

import {ProtectedBuyFactory} from "src/ProtectedBuyFactory.sol";
import {IProtectedBuyRouter, IProtectedBuyRouterTypes as T} from "src/interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool, ICollateralTracker} from "src/interfaces/IPanoptic.sol";
import {IWETH} from "src/interfaces/IWETH.sol";
import {BaseAddresses as B} from "src/libraries/BaseAddresses.sol";
import {DeployLib} from "script/DeployLib.sol";
import {PanopticParams} from "script/PanopticParams.sol";
import {SeedLib} from "script/SeedLib.sol";

interface IPanopticFactoryV3 {
    function deployNewPool(address token0, address token1, uint24 fee, address riskEngine, uint96 salt)
        external
        returns (address);
}

/// @notice The router on Base: the factory and the WETH/USDC market on Base's v3 WETH/USDC 5 bps pool, where WETH is
///         token0 (the reverse of mainnet) and WETH is the OP Stack predeploy. Panoptic V2 is not on Base, so the test
///         deploys it on the fork from its build artifacts (this file cannot import Panoptic's contracts: they compile
///         without via-IR, the router needs it).
/// @dev Needs BASE_RPC_URL (skips without it); BASE_FORK_BLOCK pins a block.
contract BaseForkTest is Test {
    IERC20 internal constant USDC = IERC20(B.USDC);

    IPanopticPool internal pp;
    DeployLib.Deployment internal dep;
    IProtectedBuyRouter internal router;
    T.Params internal params;
    address internal panopticMath;
    address internal interactionHelper;

    address internal timelock = makeAddr("base-timelock");
    address internal guardian = makeAddr("base-guardian");
    address internal upgrader = makeAddr("base-upgrader");
    address internal seller = makeAddr("base-seller");
    address internal alice = makeAddr("base-alice");

    function setUp() public {
        string memory rpc = vm.envOr("BASE_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        uint256 blockNumber = vm.envOr("BASE_FORK_BLOCK", uint256(0));
        if (blockNumber == 0) vm.createSelectFork(rpc);
        else vm.createSelectFork(rpc, blockNumber);
        address[5] memory actors = [timelock, guardian, upgrader, seller, alice];
        for (uint256 i; i < actors.length; i++) {
            vm.etch(actors[i], "");
        }

        pp = IPanopticPool(_deployPanoptic());
        params = DeployLib.defaultParams();
        ProtectedBuyFactory factory =
            DeployLib.deployFactory(address(this), ISignatureTransfer(B.PERMIT2), IWETH(B.WETH));
        dep = DeployLib.addMarket(
            factory,
            pp,
            IERC20(B.WETH),
            DeployLib.config(timelock, guardian, upgrader, params, DeployLib.WETH_MAX_BOUNTY)
        );
        router = IProtectedBuyRouter(address(dep.router));
    }

    /// @dev Panoptic V2 core for v3 and a market on the WETH/USDC 5 bps pool, as `PanopticDeployLib` does in scripts.
    function _deployPanoptic() internal returns (address) {
        address sfpm = vm.deployCode(
            "SemiFungiblePositionManagerV3.sol:SemiFungiblePositionManagerV3",
            abi.encode(B.V3_FACTORY, 2100 ether, 10_000)
        );
        address admin = address(this);
        address pg = vm.deployCode("PanopticGuardian.sol:PanopticGuardian", abi.encode(admin, admin));
        address builderFactory = vm.deployCode("Builder.sol:BuilderFactory", abi.encode(pg));
        bytes32 builderInitCodeHash =
            keccak256(abi.encodePacked(vm.getCode("Builder.sol:BuilderWallet"), abi.encode(builderFactory)));
        RiskEngineParameters memory rp = PanopticParams.blueChipMainnet();
        address riskEngine =
            vm.deployCode("RiskEngine.sol:RiskEngineV2", abi.encode(pg, builderFactory, builderInitCodeHash, rp));
        address proxy = vm.deployCode("RiskEngineProxy.sol:RiskEngineProxy", abi.encode(riskEngine, admin));
        // these three call Panoptic's external libraries: link them by hand (vm.deployCode refuses unlinked code)
        panopticMath = _deployLinked("out/PanopticMath.sol/PanopticMath.legacy.json", "");
        interactionHelper = _deployLinked("out/InteractionHelper.sol/InteractionHelper.json", "");
        address ctRef = _deployLinked("out/CollateralTracker.sol/CollateralTrackerV2.json", "");
        address poolRef = _deployLinked("out/PanopticPool.sol/PanopticPoolV2.json", abi.encode(sfpm));
        address factory = _deployLinked(
            "out/PanopticFactoryV3.sol/PanopticFactoryV3.json",
            abi.encode(sfpm, B.V3_FACTORY, poolRef, ctRef, new bytes32[](0), new uint256[][](0), new uint256[][](0))
        );
        return IPanopticFactoryV3(factory).deployNewPool(B.WETH, B.USDC, 500, proxy, 0);
    }

    /// @dev Deploy an artifact's creation code with Panoptic's libraries (deployed so far) linked in.
    function _deployLinked(string memory artifact, bytes memory args) internal returns (address deployed) {
        string memory code = vm.parseJsonString(vm.readFile(artifact), ".bytecode.object");
        code = _link(code, "lib/panoptic-v2-core/contracts/libraries/PanopticMath.sol:PanopticMath", panopticMath);
        code = _link(
            code, "lib/panoptic-v2-core/contracts/libraries/InteractionHelper.sol:InteractionHelper", interactionHelper
        );
        bytes memory initCode = bytes.concat(vm.parseBytes(code), args);
        assembly ("memory-safe") {
            deployed := create(0, add(initCode, 0x20), mload(initCode))
        }
        require(deployed != address(0), artifact);
    }

    /// @dev Solidity's link placeholder: __$ + the first 34 hex digits of keccak256(fully qualified name) + $__.
    function _link(string memory code, string memory lib, address at) internal pure returns (string memory) {
        string memory hash = vm.toString(keccak256(bytes(lib))); // 0x + 64 hex digits
        string memory placeholder = string.concat("__$", _slice(hash, 2, 36), "$__");
        if (at == address(0)) return code; // not deployed yet: nothing that needs it may be deployed either
        string memory addr = _slice(vm.toLowercase(vm.toString(at)), 2, 42);
        return vm.replace(code, placeholder, addr);
    }

    function _slice(string memory s, uint256 from, uint256 to) internal pure returns (string memory) {
        bytes memory b = bytes(s);
        bytes memory out = new bytes(to - from);
        for (uint256 i = from; i < to; i++) {
            out[i - from] = b[i];
        }
        return string(out);
    }

    function _sellPuts(uint256 usdc) internal {
        uint16[] memory floors = new uint16[](3);
        (floors[0], floors[1], floors[2]) = (8500, 9000, 9500);
        deal(address(USDC), seller, usdc);
        vm.startPrank(seller);
        SeedLib.sellGridPuts(
            pp, ICollateralTracker(router.CT_QUOTE()), seller, usdc, params.gridSpacing, params.width, floors, 0, true
        );
        vm.stopPrank();
    }

    function _buyParams(uint256 usdcIn) internal view returns (T.BuyParams memory p) {
        p.quoteIn = usdcIn;
        p.reserveBps = 500;
        p.floorBps = 9000;
        p.minCoverageBps = 5000;
        p.putLimits = [int24(-887_272), int24(887_272), int24(8_388_607)];
        p.mode = T.RehedgeMode.TRAILING_PCT;
        p.deadline = vm.getBlockTimestamp() + 1 hours;
    }

    function _unwindParams(uint256 id, uint128 amount, T.UnwindMode mode)
        internal
        view
        returns (T.UnwindParams memory u)
    {
        u.positionId = id;
        u.amount = amount;
        u.mode = mode;
        u.limits = [int24(-887_272), int24(887_272), int24(8_388_607)];
        u.deadline = vm.getBlockTimestamp() + 1 hours;
    }

    // ------------------------------------------------------------------ tests

    function test_base_deployment_wiring() public view {
        DeployLib.check(dep, timelock, guardian, upgrader);
        assertEq(router.ASSET(), B.WETH);
        assertEq(router.QUOTE(), B.USDC);
        assertTrue(router.ASSET_IS_TOKEN0(), "WETH is token0 on Base");
        assertEq(address(dep.factory.getMarket(dep.key).swapPool), B.V3_WETH_USDC_500);
    }

    /// @dev Buy with USDC, receive native ETH (unwrapped from the WETH predeploy through the proxy), then leave in two
    ///      steps: a partial RETURN_RESERVE unwind and a full one.
    function test_base_buyAndUnwind() public {
        _sellPuts(2_000_000e6);
        uint256 usdcIn = 20_000e6;
        deal(address(USDC), alice, usdcIn);
        vm.startPrank(alice);
        USDC.approve(address(router), usdcIn);
        uint256 id = router.protectedBuy(_buyParams(usdcIn));
        vm.stopPrank();

        T.PositionView memory pos = router.getPosition(id);
        assertGt(pos.notional, 0, "covered");
        assertEq(dep.router.balanceOf(alice, id), 1, "receipt");
        uint256 ethGot = alice.balance;
        assertGt(ethGot, 0, "ETH delivered");
        assertLt(ethGot, pos.notional, "part of the ETH sits in the reserve");
        // asset is token0: a lower ETH price is a lower tick, so the put's range lies below the current tick
        int24 strike = router.getBucket(pos.bucketId).strike;
        assertLt(strike, pp.getCurrentTick());

        vm.warp(vm.getBlockTimestamp() + 1 hours);
        vm.roll(vm.getBlockNumber() + 1800);
        vm.prank(alice);
        router.unwind(_unwindParams(id, pos.notional / 2, T.UnwindMode.RETURN_RESERVE));
        assertGt(alice.balance, ethGot, "reserve returned in ETH");
        assertEq(router.getPosition(id).notional, pos.notional - pos.notional / 2);

        uint256 before = alice.balance;
        uint256 usdcBefore = USDC.balanceOf(alice);
        vm.prank(alice);
        router.unwind(_unwindParams(id, pos.notional - pos.notional / 2, T.UnwindMode.RETURN_RESERVE));
        assertEq(router.ownerOf(id), address(0), "closed");
        assertGt(alice.balance + USDC.balanceOf(alice), before + usdcBefore, "rest of the reserve returned");
    }
}
