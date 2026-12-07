// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IUniswapV3Pool} from "univ3-core/interfaces/IUniswapV3Pool.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";

import {TokenId} from "panoptic/types/TokenId.sol";
import {LeftRightUnsigned} from "panoptic/types/LeftRight.sol";

import {ProtectedBuyRouter} from "src/ProtectedBuyRouter.sol";
import {IProtectedBuyRouter, IProtectedBuyRouterTypes} from "src/interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool, ICollateralTracker} from "src/interfaces/IPanoptic.sol";
import {BucketLib} from "src/libraries/BucketLib.sol";
import {AccountingLib} from "src/libraries/AccountingLib.sol";
import {MainnetAddresses as M} from "src/libraries/MainnetAddresses.sol";
import {RiskParameters} from "panoptic/types/RiskParameters.sol";
import {DeployLib} from "script/DeployLib.sol";

/// @notice Shared fixture for router fork tests: deploys the router on a mainnet fork, provides a put seller on the
///         router's grid, price-moving helpers and an accounting invariant check. Skips without MAINNET_RPC_URL.
abstract contract RouterForkBase is Test {
    IPanopticPool internal constant PP = IPanopticPool(M.PANOPTIC_POOL_USDC_WETH);
    IERC20 internal constant USDC = IERC20(M.USDC);
    IERC20 internal constant WETH = IERC20(M.WETH);
    IUniswapV3Pool internal constant V3 = IUniswapV3Pool(M.V3_USDC_WETH_500);
    ICollateralTracker internal constant CT_QUOTE = ICollateralTracker(M.PANOPTIC_CT_USDC);
    ICollateralTracker internal constant CT_ASSET = ICollateralTracker(M.PANOPTIC_CT_WETH);
    int24 internal constant MAX_LIMIT = 887_272;

    IProtectedBuyRouter internal router;
    DeployLib.Deployment internal dep;
    IProtectedBuyRouterTypes.Params internal params;

    address internal timelock = makeAddr("timelock");
    address internal upgrader = makeAddr("upgrader");
    address internal guardian = makeAddr("guardian");
    address internal seller = makeAddr("seller");
    address internal keeper = makeAddr("keeper");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");

    TokenId[] internal sellerList;

    function setUp() public virtual {
        string memory rpc = vm.envOr("MAINNET_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        uint256 blockNumber = vm.envOr("FORK_BLOCK", uint256(0));
        if (blockNumber == 0) vm.createSelectFork(rpc);
        else vm.createSelectFork(rpc, blockNumber);

        // makeAddr() addresses can have code on mainnet (e.g. EIP-7702 delegations that forward ETH): clear it
        address[8] memory actors = [timelock, upgrader, guardian, seller, keeper, alice, bob, carol];
        for (uint256 i; i < actors.length; i++) {
            vm.etch(actors[i], "");
        }

        params = DeployLib.defaultParams();
        dep = DeployLib.deployMainnet(address(this), timelock, guardian, upgrader, params);
        router = IProtectedBuyRouter(address(dep.router));

        // seller collateral for selling puts on the router's grid
        deal(address(USDC), seller, 5_000_000e6);
        vm.startPrank(seller);
        USDC.approve(address(CT_QUOTE), type(uint256).max);
        CT_QUOTE.deposit(5_000_000e6, seller);
        vm.stopPrank();

        vm.label(address(router), "router");
        vm.label(address(PP), "PanopticPool");
    }

    // ------------------------------------------------------------------ market helpers

    function _tick() internal view returns (int24) {
        return PP.getCurrentTick();
    }

    /// @dev The strike the router will pick for `floorBps` at the current price.
    function _targetStrike(uint16 floorBps) internal view returns (int24) {
        return BucketLib.snap(_tick() + BucketLib.tickOffsetForBps(floorBps, false), params.gridSpacing);
    }

    function _shortPut(int24 strike) internal view returns (TokenId) {
        return TokenId.wrap(uint256(PP.poolId())).addLeg(0, 1, 1, 0, 0, 0, strike, params.width);
    }

    /// @dev Seller sells `size` ETH of puts on the chunk the router uses at `strike`.
    function _sellPuts(int24 strike, uint128 size) internal {
        TokenId t = _shortPut(strike);
        sellerList.push(t);
        TokenId[] memory ops = new TokenId[](1);
        ops[0] = t;
        uint128[] memory sizes = new uint128[](1);
        sizes[0] = size;
        int24[3][] memory lim = new int24[3][](1);
        lim[0] = [-MAX_LIMIT, MAX_LIMIT, int24(8_388_607)];
        vm.prank(seller);
        PP.dispatch(ops, sellerList, sizes, lim, false, 0);
    }

    function _buyParams(
        uint256 quoteIn,
        uint16 floorBps,
        uint16 minCoverageBps,
        IProtectedBuyRouterTypes.RehedgeMode mode
    ) internal view returns (IProtectedBuyRouterTypes.BuyParams memory p) {
        p.quoteIn = quoteIn;
        p.minAssetOut = 0;
        p.reserveBps = 500;
        p.floorBps = floorBps;
        p.minCoverageBps = minCoverageBps;
        p.putLimits = [-MAX_LIMIT, MAX_LIMIT, int24(8_388_607)];
        p.mode = mode;
        p.deadline = vm.getBlockTimestamp() + 1 hours;
    }

    function _buy(address user, uint256 quoteIn) internal returns (uint256 id) {
        return _buy(user, quoteIn, 9000, 5000, IProtectedBuyRouterTypes.RehedgeMode.TRAILING_PCT);
    }

    function _buy(
        address user,
        uint256 quoteIn,
        uint16 floorBps,
        uint16 minCov,
        IProtectedBuyRouterTypes.RehedgeMode mode
    ) internal returns (uint256 id) {
        deal(address(USDC), user, quoteIn);
        vm.startPrank(user);
        USDC.approve(address(router), quoteIn);
        id = router.protectedBuy(_buyParams(quoteIn, floorBps, minCov, mode));
        vm.stopPrank();
    }

    function _unwindParams(uint256 id, uint128 amount, IProtectedBuyRouterTypes.UnwindMode mode)
        internal
        view
        returns (IProtectedBuyRouterTypes.UnwindParams memory u)
    {
        u.positionId = id;
        u.amount = amount;
        u.mode = mode;
        u.limits = [-MAX_LIMIT, MAX_LIMIT, int24(8_388_607)];
        u.deadline = vm.getBlockTimestamp() + 1 hours;
    }

    // ------------------------------------------------------------------ price helpers

    function uniswapV3SwapCallback(int256 a0, int256 a1, bytes calldata) external {
        require(msg.sender == address(V3));
        if (a0 > 0) deal(address(USDC), msg.sender, USDC.balanceOf(msg.sender) + uint256(a0));
        if (a1 > 0) deal(address(WETH), msg.sender, WETH.balanceOf(msg.sender) + uint256(a1));
    }

    /// @dev Swap the v3 pool to `target` and let Panoptic's internal oracle catch up.
    function _moveTickTo(int24 target) internal {
        for (uint256 i; i < 40; i++) {
            int24 t = _tick();
            if (t >= target - 5 && t <= target + 5) break;
            V3.swap(address(this), t > target, type(int128).max, TickMath.getSqrtPriceAtTick(target), "");
        }
        _settleOracle();
    }

    function _settleOracle() internal {
        _settleOracle(40);
    }

    /// @dev Each poke records one observation; Panoptic's TWAP needs a few hours to follow a large move.
    function _settleOracle(uint256 rounds) internal {
        for (uint256 i; i < rounds; i++) {
            // vm.getBlock*: under via-IR, block.timestamp reads in one function can be cached
            vm.warp(vm.getBlockTimestamp() + 64);
            vm.roll(vm.getBlockNumber() + 5);
            PP.pokeOracle();
        }
    }

    /// @dev Round-trip swaps that keep the price where it is but generate fees (and so premium) in range.
    function _churn(uint256 rounds) internal {
        for (uint256 i; i < rounds; i++) {
            int24 t = _tick();
            V3.swap(address(this), true, 2_000_000e6, TickMath.getSqrtPriceAtTick(t - 300), "");
            V3.swap(address(this), false, type(int128).max, TickMath.getSqrtPriceAtTick(t), "");
        }
    }

    // ------------------------------------------------------------------ accounting invariant

    /// @dev Spec §9 invariant 1, on the share ledger: after checkpointing every bucket, the router's share balance in
    ///      each token equals the holders' claims + the insurance fund + premium Panoptic has not collected yet.
    ///      `ids` must list every open position.
    function _assertAccounting(uint256[] memory ids) internal {
        uint256 nb = router.bucketCount();
        for (uint32 b = 1; b <= nb; b++) {
            if (router.getBucket(b).slotMask != 0) {
                vm.prank(keeper);
                router.checkpoint(b);
            }
        }
        int256[2] memory expected = [router.insurance(0), router.insurance(1)];
        for (uint256 i; i < ids.length; i++) {
            if (router.ownerOf(ids[i]) == address(0)) continue;
            (int256 u, int256 e) = router.positionClaimShares(ids[i]);
            expected[0] += u;
            expected[1] += e;
        }
        uint256[] memory listRaw = router.positionList();
        if (listRaw.length > 0) {
            TokenId[] memory list = new TokenId[](listRaw.length);
            for (uint256 i; i < list.length; i++) {
                list[i] = TokenId.wrap(listRaw[i]);
            }
            (, LeftRightUnsigned owed,,,) = PP.getFullPositionsData(address(router), true, list);
            (uint256 fee) = _premiumFee();
            expected[0] += int256(CT_QUOTE.convertToShares((uint256(owed.rightSlot()) * (10_000 + fee)) / 10_000));
            expected[1] += int256(CT_ASSET.convertToShares((uint256(owed.leftSlot()) * (10_000 + fee)) / 10_000));
        }
        int256 held0 = int256(CT_QUOTE.balanceOf(address(router)));
        int256 held1 = int256(CT_ASSET.balanceOf(address(router)));
        // tolerance: share/asset rounding on each conversion (a few shares per operation)
        // Tolerance: conversion rounding, plus a small surplus because premium is accrued at the current tick while
        // Panoptic settles burns at the last on-chain accumulator (users are charged a hair more, never less).
        // ~1e6 shares per asset unit: floors are ≈ 0.0001 USDC and 1e6 wei; relative part is 0.001% of holdings.
        assertApproxEqAbs(held0, expected[0], _max(1e8, held0 / 1e5), "USDC shares: held vs claims + fund + pending");
        assertApproxEqAbs(held1, expected[1], _max(1e12, held1 / 1e5), "WETH shares: held vs claims + fund + pending");
    }

    function _max(int256 a, int256 b) internal pure returns (uint256) {
        return uint256(a > b ? a : b);
    }

    function _premiumFee() internal view returns (uint256) {
        (bool ok, bytes memory ret) = address(PP).staticcall(abi.encodeWithSignature("getRiskParameters(uint256)", 0));
        require(ok);
        (uint256 rp,) = abi.decode(ret, (uint256, int24));
        // RiskParameters packs premiumFee at bits 14..27 (see panoptic types/RiskParameters.sol)
        return _premiumFeeOf(rp);
    }

    function _premiumFeeOf(uint256 rp) internal pure returns (uint256) {
        return uint256(RiskParametersShim.premiumFee(rp));
    }

    function _ids(uint256 a) internal pure returns (uint256[] memory l) {
        l = new uint256[](1);
        l[0] = a;
    }

    function _ids(uint256 a, uint256 b) internal pure returns (uint256[] memory l) {
        l = new uint256[](2);
        (l[0], l[1]) = (a, b);
    }

    receive() external payable {}
}

library RiskParametersShim {
    function premiumFee(uint256 rp) internal pure returns (uint16) {
        return RiskParameters.wrap(rp).premiumFee();
    }
}
