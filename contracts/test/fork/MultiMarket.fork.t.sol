// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ProxyAdmin} from "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";
import {IUniswapV3Pool} from "univ3-core/interfaces/IUniswapV3Pool.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";
import {TokenId} from "panoptic/types/TokenId.sol";

import {ProtectedBuyFactory} from "src/ProtectedBuyFactory.sol";
import {ProtectedBuyRouter} from "src/ProtectedBuyRouter.sol";
import {KeeperModule} from "src/router/KeeperModule.sol";
import {UserModule} from "src/router/UserModule.sol";
import {IProtectedBuyRouter, IProtectedBuyRouterTypes as T} from "src/interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool, ICollateralTracker} from "src/interfaces/IPanoptic.sol";
import {IWETH} from "src/interfaces/IWETH.sol";
import {BucketLib} from "src/libraries/BucketLib.sol";
import {MainnetAddresses as M} from "src/libraries/MainnetAddresses.sol";
import {DeployLib} from "script/DeployLib.sol";

/// @notice One factory, three mainnet markets: USDC/WETH (asset WETH, token1, native ETH out), WBTC/USDC (asset WBTC,
///         token0, plain ERC-20 on both sides) and WBTC/WETH (quote WETH: pay and get paid in native ETH). Panoptic's
///         WBTC markets hold almost no collateral, so the tests bring their own put seller. Skips without
///         MAINNET_RPC_URL.
contract MultiMarketForkTest is Test {
    int24 internal constant MAX_LIMIT = 887_272;

    struct Market {
        IProtectedBuyRouter router;
        IPanopticPool pp;
        IUniswapV3Pool v3;
        IERC20 asset;
        IERC20 quote;
        bool assetIsToken0;
        T.Params params;
        bytes32 key;
    }

    ProtectedBuyFactory internal factory;
    Market internal eth; // USDC/WETH, asset WETH
    Market internal btc; // WBTC/USDC, asset WBTC
    Market internal btcEth; // WBTC/WETH, asset WBTC, quote WETH

    address internal timelock = makeAddr("mm-timelock");
    address internal guardian = makeAddr("mm-guardian");
    address internal upgrader = makeAddr("mm-upgrader");
    address internal seller = makeAddr("mm-seller");
    address internal alice = makeAddr("mm-alice");
    address internal anyone = makeAddr("mm-anyone");
    IUniswapV3Pool internal swapping; // pool whose callback we expect

    function setUp() public {
        string memory rpc = vm.envOr("MAINNET_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        uint256 blockNumber = vm.envOr("FORK_BLOCK", uint256(0));
        if (blockNumber == 0) vm.createSelectFork(rpc);
        else vm.createSelectFork(rpc, blockNumber);
        address[6] memory actors = [timelock, guardian, upgrader, seller, alice, anyone];
        for (uint256 i; i < actors.length; i++) {
            vm.etch(actors[i], "");
        }

        factory = DeployLib.deployFactory(address(this), ISignatureTransfer(M.PERMIT2), IWETH(M.WETH));
        eth = _addMarket(M.PANOPTIC_POOL_USDC_WETH, M.WETH, DeployLib.defaultParams(), DeployLib.WETH_MAX_BOUNTY);

        // WBTC: bounties in satoshis, and a grid that fits the 0.3% pool's tick spacing of 60
        T.Params memory p = DeployLib.defaultParams();
        (p.keeperBounty, p.liquidationBounty) = (3000, 6000);
        p.gridSpacing = 240;
        p.width = 16; // 16 * 60 = 960 ticks, the same ≈ 10% range as the ETH market
        btc = _addMarket(M.PANOPTIC_POOL_WBTC_USDC, M.WBTC, p, 100_000);

        T.Params memory q = DeployLib.defaultParams();
        (q.keeperBounty, q.liquidationBounty) = (3000, 6000);
        btcEth = _addMarket(M.PANOPTIC_POOL_WBTC_WETH, M.WBTC, q, 100_000);
    }

    function _addMarket(address pp, address asset, T.Params memory params, uint96 maxBounty)
        internal
        returns (Market memory m)
    {
        DeployLib.Deployment memory d = DeployLib.addMarket(
            factory, IPanopticPool(pp), IERC20(asset), DeployLib.config(timelock, guardian, upgrader, params, maxBounty)
        );
        m.router = IProtectedBuyRouter(address(d.router));
        m.pp = IPanopticPool(pp);
        m.v3 = IUniswapV3Pool(abi.decode(m.pp.poolKey(), (address)));
        m.asset = IERC20(asset);
        m.quote = IERC20(m.router.QUOTE());
        m.assetIsToken0 = m.router.ASSET_IS_TOKEN0();
        m.params = params;
        m.key = d.key;
    }

    // ------------------------------------------------------------------ factory

    function test_fork_factory_listsAndWiresMarkets() public view {
        ProtectedBuyFactory.MarketInfo[] memory list = factory.getMarkets();
        assertEq(list.length, 3);
        assertEq(list[0].router, address(eth.router));
        assertEq(list[1].router, address(btc.router));
        assertEq(list[2].router, address(btcEth.router));
        for (uint256 i; i < 3; i++) {
            assertEq(uint8(list[i].stage), uint8(ProtectedBuyFactory.Stage.LIVE));
        }

        // token roles and orientation come from the market
        assertEq(eth.router.ASSET(), M.WETH);
        assertEq(eth.router.QUOTE(), M.USDC);
        assertFalse(eth.assetIsToken0);
        assertEq(btc.router.ASSET(), M.WBTC);
        assertEq(btc.router.QUOTE(), M.USDC);
        assertTrue(btc.assetIsToken0);
        assertEq(btcEth.router.QUOTE(), M.WETH);
        assertEq(list[1].swapPool, M.V3_WBTC_USDC_3000);

        // configuration reaches the router
        ProtectedBuyRouter r = ProtectedBuyRouter(payable(address(btc.router)));
        assertEq(r.owner(), timelock);
        assertEq(r.guardian(), guardian);
        assertEq(r.MAX_BOUNTY(), 100_000);
        assertEq(btc.router.params().gridSpacing, 240);
        assertEq(btc.router.params().keeperBounty, 3000);
        assertEq(ProtectedBuyRouter(payable(address(eth.router))).MAX_BOUNTY(), 0.05 ether);

        // each router is its own proxy, upgradable by the configured upgrader, running the approved code
        Market[3] memory all = [eth, btc, btcEth];
        for (uint256 i; i < 3; i++) {
            address router = address(all[i].router);
            ProtectedBuyFactory.Market memory m = factory.getMarket(all[i].key);
            assertEq(ProxyAdmin(DeployLib.adminOf(router)).owner(), upgrader);
            assertEq(DeployLib.implementationOf(router), m.implementation);
            ProtectedBuyRouter impl = ProtectedBuyRouter(payable(m.implementation));
            assertEq(impl.KEEPER_MODULE(), m.keeperModule);
            assertEq(impl.BUY_MODULE(), m.buyModule);
            assertEq(impl.USER_MODULE(), m.userModule);
            assertEq(impl.VIEW_MODULE(), m.viewModule);
            assertEq(address(impl.ASSET()), address(all[i].asset));
        }
    }

    function test_fork_factory_rules() public {
        ProtectedBuyFactory.Config memory c =
            DeployLib.config(timelock, guardian, upgrader, DeployLib.defaultParams(), DeployLib.WETH_MAX_BOUNTY);

        // only the owner creates markets, once per (market, asset)
        vm.prank(anyone);
        vm.expectRevert(ProtectedBuyFactory.Unauthorized.selector);
        factory.createMarket(IPanopticPool(M.PANOPTIC_POOL_USDC_WETH), IERC20(M.USDC), c);
        vm.expectRevert(ProtectedBuyFactory.MarketExists.selector);
        factory.createMarket(IPanopticPool(M.PANOPTIC_POOL_USDC_WETH), IERC20(M.WETH), c);

        // the asset must be one of the market's tokens; Uniswap v4 markets are refused
        vm.expectRevert(ProtectedBuyFactory.InvalidMarket.selector);
        factory.createMarket(IPanopticPool(M.PANOPTIC_POOL_USDC_WETH), IERC20(M.WBTC), c);
        vm.expectRevert(ProtectedBuyFactory.InvalidMarket.selector);
        factory.createMarket(
            IPanopticPool(0x000000007588B488d180899cDEa2080a886D2441),
            /* v4 ETH/USDC */
            IERC20(M.USDC),
            c
        );

        // a second router for the same Panoptic market, protecting the other token
        bytes32 key = factory.createMarket(IPanopticPool(M.PANOPTIC_POOL_USDC_WETH), IERC20(M.USDC), c);

        // stages: only the approved code for the current stage, in order, from anyone
        vm.startPrank(anyone);
        vm.expectRevert(ProtectedBuyFactory.UnapprovedCode.selector);
        factory.deployNext(key, type(UserModule).creationCode);
        vm.expectRevert(ProtectedBuyFactory.UnapprovedCode.selector);
        factory.deployNext(key, bytes.concat(type(KeeperModule).creationCode, hex"00"));
        factory.deployNext(key, type(KeeperModule).creationCode);
        vm.expectRevert(ProtectedBuyFactory.WrongStage.selector);
        factory.deployNext(bytes32(uint256(1)), type(KeeperModule).creationCode);
        vm.stopPrank();

        // configuration can change until the router exists, then not
        vm.prank(anyone);
        vm.expectRevert(ProtectedBuyFactory.Unauthorized.selector);
        factory.setConfig(key, c);
        factory.setConfig(key, c);
        vm.expectRevert(ProtectedBuyFactory.WrongStage.selector);
        factory.setConfig(eth.key, c);
        vm.expectRevert(ProtectedBuyFactory.WrongStage.selector);
        factory.deployNext(eth.key, type(ProtectedBuyRouter).creationCode);

        assertEq(factory.marketCount(), 4);
        assertEq(uint8(factory.getMarket(key).stage), uint8(ProtectedBuyFactory.Stage.BUY));
    }

    // ------------------------------------------------------------------ WBTC/USDC: ERC-20 asset, asset = token0

    function test_fork_wbtc_buyTopUpUnwind() public {
        _seed(btc, 5_000_000e6);
        uint256 id = _buy(btc, alice, 20_000e6, 0);
        T.PositionView memory pos = btc.router.getPosition(id);
        assertGt(pos.notional, 0);
        uint256 got = btc.asset.balanceOf(alice);
        assertGt(got, 0, "WBTC delivered as ERC-20");
        assertLt(got, pos.notional, "part of the WBTC sits in the reserve");
        // asset is token0: a lower WBTC price is a lower tick, so the put's chunk lies below the current tick
        int24 strike = btc.router.getBucket(pos.bucketId).strike;
        assertLt(strike + BucketLib.halfRange(btc.params.width, 60), btc.pp.getCurrentTick());

        // top up with WBTC by approval; ETH is refused for a non-WETH asset
        deal(address(btc.asset), alice, got + 10_000);
        vm.startPrank(alice);
        btc.asset.approve(address(btc.router), 10_000);
        btc.router.topUp(id, 10_000);
        assertGt(btc.router.getPosition(id).sharesAsset, pos.sharesAsset, "reserve grew");
        vm.deal(alice, 1 ether);
        vm.expectRevert(T.InvalidAmount.selector);
        btc.router.topUp{value: 1000}(id, 1000);

        // sell & close half: the WBTC comes from the wallet by approval, USDC comes back
        uint128 half = pos.notional / 2;
        btc.asset.approve(address(btc.router), half);
        uint256 usdcBefore = btc.quote.balanceOf(alice);
        (uint256 assetOut, uint256 quoteOut) =
            btc.router.unwind(_unwindParams(id, half, T.UnwindMode.SELL_AND_CLOSE, 0));
        assertEq(assetOut, 0);
        assertEq(btc.quote.balanceOf(alice) - usdcBefore, quoteOut);
        assertGt(quoteOut, BucketLib.assetToQuote(half, btc.pp.getCurrentTick(), true) * 98 / 100, "~market value");

        // keep-my-asset close of the rest: reserve back in WBTC and USDC, no ETH involved
        uint256 btcBefore = btc.asset.balanceOf(alice);
        (assetOut,) = btc.router.unwind(_unwindParams(id, pos.notional - half, T.UnwindMode.RETURN_RESERVE, 0));
        vm.stopPrank();
        assertEq(btc.asset.balanceOf(alice) - btcBefore, assetOut);
        assertEq(btc.router.ownerOf(id), address(0), "position closed");
    }

    function test_fork_wbtc_crash_putPaysInUsdc() public {
        _seed(btc, 5_000_000e6);
        uint256 id = _buy(btc, alice, 20_000e6, 0);
        T.PositionView memory pos = btc.router.getPosition(id);
        int24 strike = btc.router.getBucket(pos.bucketId).strike;
        int24 half = BucketLib.halfRange(btc.params.width, 60);

        // WBTC falls well below the put's range (lower tick for a token0 asset)
        _moveTickTo(btc, strike - half - 1500);
        _settleOracle(btc, 200);
        uint256 marketValue = BucketLib.assetToQuote(pos.notional, btc.pp.getCurrentTick(), true);
        uint256 strikeValue = BucketLib.assetToQuote(pos.notional, strike, true);

        deal(address(btc.asset), alice, pos.notional); // the wallet holds the full amount to sell
        vm.startPrank(alice);
        btc.asset.approve(address(btc.router), pos.notional);
        uint256 usdcBefore = btc.quote.balanceOf(alice);
        btc.router.unwind(_unwindParams(id, pos.notional, T.UnwindMode.SELL_AND_CLOSE, 0));
        vm.stopPrank();
        uint256 got = btc.quote.balanceOf(alice) - usdcBefore;
        emit log_named_uint("WBTC notional (sats)", pos.notional);
        emit log_named_uint("USDC received", got);
        emit log_named_uint("market value", marketValue);
        emit log_named_uint("strike value", strikeValue);
        assertGt(got, (strikeValue * 98) / 100, "locks in the strike value");
        assertGt(got, (marketValue * 110) / 100, "well above selling unprotected");
    }

    // ------------------------------------------------------------------ WBTC/WETH: quote is WETH, paid as ETH

    function test_fork_wbtcEth_payAndGetPaidInEth() public {
        _seed(btcEth, 500 ether);
        vm.deal(alice, 10 ether);
        uint256 id = _buy(btcEth, alice, 5 ether, 5 ether);
        assertEq(alice.balance, 5 ether, "paid 5 ETH");
        assertEq(IERC20(M.WETH).balanceOf(alice), 0, "no WETH approval or balance involved");
        T.PositionView memory pos = btcEth.router.getPosition(id);
        assertGt(btcEth.asset.balanceOf(alice), 0);

        // the ETH sent must match the amount paid
        T.BuyParams memory p = _buyParams(1 ether);
        vm.prank(alice);
        vm.expectRevert(T.InvalidAmount.selector);
        btcEth.router.protectedBuy{value: 0.5 ether}(p);

        // sell & close: WBTC in by approval, the quote back as native ETH
        deal(address(btcEth.asset), alice, pos.notional);
        vm.startPrank(alice);
        btcEth.asset.approve(address(btcEth.router), pos.notional);
        uint256 ethBefore = alice.balance;
        (, uint256 quoteOut) = btcEth.router.unwind(_unwindParams(id, pos.notional, T.UnwindMode.SELL_AND_CLOSE, 0));
        vm.stopPrank();
        assertEq(alice.balance - ethBefore, quoteOut, "paid out in ETH");
        assertGt(quoteOut, 4 ether, "about the ETH paid in");
        assertEq(IERC20(M.WETH).balanceOf(alice), 0);
    }

    // ------------------------------------------------------------------ helpers

    /// @dev A seller deposits `quoteAmount` and sells puts on the three grid strikes around the router's 90% target,
    ///      so the buy's own price impact cannot move it off the seller's chunks.
    function _seed(Market memory m, uint256 quoteAmount) internal {
        _settleOracle(m, 40);
        deal(address(m.quote), seller, quoteAmount);
        vm.startPrank(seller);
        ICollateralTracker ct = ICollateralTracker(m.router.CT_QUOTE());
        m.quote.approve(address(ct), quoteAmount);
        ct.deposit(quoteAmount, seller);

        int24 tick = m.pp.getCurrentTick();
        int24 target = BucketLib.snap(tick + BucketLib.tickOffsetForBps(9000, m.assetIsToken0), m.params.gridSpacing);
        uint256 assetIdx = m.assetIsToken0 ? 0 : 1;
        TokenId[] memory list = new TokenId[](3);
        for (uint256 i; i < 3; i++) {
            int24 strike = target + (int24(int256(i)) - 1) * m.params.gridSpacing;
            list[i] =
                TokenId.wrap(uint256(m.pp.poolId())).addLeg(0, 1, assetIdx, 0, 1 - assetIdx, 0, strike, m.params.width);
            TokenId[] memory ops = new TokenId[](1);
            ops[0] = list[i];
            TokenId[] memory fin = new TokenId[](i + 1);
            for (uint256 j; j <= i; j++) {
                fin[j] = list[j];
            }
            uint128[] memory sizes = new uint128[](1);
            // a quarter of the collateral per strike, in asset units at the strike
            sizes[0] = uint128(BucketLib.quoteToAsset(quoteAmount / 4, strike, m.assetIsToken0));
            int24[3][] memory lim = new int24[3][](1);
            lim[0] = [-MAX_LIMIT, MAX_LIMIT, int24(8_388_607)];
            m.pp.dispatch(ops, fin, sizes, lim, false, 0);
        }
        vm.stopPrank();
    }

    function _buyParams(uint256 quoteIn) internal view returns (T.BuyParams memory p) {
        p.quoteIn = quoteIn;
        p.reserveBps = 500;
        p.floorBps = 9000;
        p.minCoverageBps = 10_000;
        p.putLimits = [-MAX_LIMIT, MAX_LIMIT, int24(8_388_607)];
        p.mode = T.RehedgeMode.TRAILING_PCT;
        p.deadline = vm.getBlockTimestamp() + 1 hours;
    }

    /// @dev Buy with `quoteIn` of the quote: approved ERC-20, or native ETH when `value` is set.
    function _buy(Market memory m, address user, uint256 quoteIn, uint256 value) internal returns (uint256 id) {
        vm.startPrank(user);
        if (value == 0) {
            deal(address(m.quote), user, quoteIn);
            m.quote.approve(address(m.router), quoteIn);
        }
        id = m.router.protectedBuy{value: value}(_buyParams(quoteIn));
        vm.stopPrank();
    }

    function _unwindParams(uint256 id, uint128 amount, T.UnwindMode mode, uint256 minQuoteOut)
        internal
        view
        returns (T.UnwindParams memory u)
    {
        u.positionId = id;
        u.amount = amount;
        u.mode = mode;
        u.limits = [-MAX_LIMIT, MAX_LIMIT, int24(8_388_607)];
        u.minQuoteOut = minQuoteOut;
        u.deadline = vm.getBlockTimestamp() + 1 hours;
    }

    function uniswapV3SwapCallback(int256 a0, int256 a1, bytes calldata) external {
        require(msg.sender == address(swapping));
        if (a0 > 0) _give(swapping.token0(), uint256(a0));
        if (a1 > 0) _give(swapping.token1(), uint256(a1));
    }

    function _give(address token, uint256 amount) internal {
        deal(token, msg.sender, IERC20(token).balanceOf(msg.sender) + amount);
    }

    function _moveTickTo(Market memory m, int24 target) internal {
        swapping = m.v3;
        for (uint256 i; i < 40; i++) {
            int24 t = m.pp.getCurrentTick();
            if (t >= target - 5 && t <= target + 5) break;
            m.v3.swap(address(this), t > target, type(int128).max, TickMath.getSqrtPriceAtTick(target), "");
        }
    }

    /// @dev Each poke records one observation; Panoptic's TWAP needs a while to follow a move.
    function _settleOracle(Market memory m, uint256 rounds) internal {
        for (uint256 i; i < rounds; i++) {
            vm.warp(vm.getBlockTimestamp() + 64);
            vm.roll(vm.getBlockNumber() + 5);
            m.pp.pokeOracle();
        }
    }

    receive() external payable {}
}
