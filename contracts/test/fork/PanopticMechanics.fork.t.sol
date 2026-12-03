// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console2} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IUniswapV3Pool} from "univ3-core/interfaces/IUniswapV3Pool.sol";

import {PanopticPoolV2} from "panoptic/PanopticPool.sol";
import {CollateralTrackerV2} from "panoptic/CollateralTracker.sol";
import {TokenId} from "panoptic/types/TokenId.sol";
import {LeftRightUnsigned, LeftRightSigned} from "panoptic/types/LeftRight.sol";

/// @notice M0 experiment: how a single-leg long ETH put behaves on the live Panoptic V2 USDC/WETH (Uniswap v3) market.
/// @dev Run with -vv to see the measurements. ETH is token1, so a LOWER ETH price is a HIGHER tick.
contract PanopticMechanicsForkTest is Test {
    PanopticPoolV2 constant PP = PanopticPoolV2(0x00000000000E98f6c5aE16835bAdF2f7cC0d49D7);
    IERC20 constant USDC = IERC20(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    IERC20 constant WETH = IERC20(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    IUniswapV3Pool constant V3_POOL = IUniswapV3Pool(0x88e6A0c2dDD26FEEb64F039a2c41296FcB3f5640);
    uint160 constant MIN_SQRT = 4_295_128_739 + 1;
    uint160 constant MAX_SQRT = 1_461_446_703_485_210_103_287_273_052_203_988_822_378_723_970_342 - 1;

    CollateralTrackerV2 ct0;
    CollateralTrackerV2 ct1;
    address seller = makeAddr("seller");
    address buyer = makeAddr("buyer");
    address exercisor = makeAddr("exercisor");

    int24 constant WIDTH = 96; // 960 ticks ≈ ±4.8%

    function setUp() public {
        string memory rpc = vm.envOr("MAINNET_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc);
        ct0 = PP.collateralToken0();
        ct1 = PP.collateralToken1();
    }

    // ------------------------------------------------------------------ helpers

    function _put(int24 strike, uint256 isLong, uint256 optionRatio) internal view returns (TokenId) {
        // asset = 1 (WETH: size in ETH), tokenType = 0 (USDC moves), riskPartner = self
        return TokenId.wrap(uint256(PP.poolId())).addLeg(0, optionRatio, 1, isLong, 0, 0, strike, WIDTH);
    }

    function _list(TokenId a) internal pure returns (TokenId[] memory l) {
        l = new TokenId[](1);
        l[0] = a;
    }

    function _list(TokenId a, TokenId b) internal pure returns (TokenId[] memory l) {
        l = new TokenId[](2);
        l[0] = a;
        l[1] = b;
    }

    function _dispatch(TokenId[] memory ops, TokenId[] memory fin, uint128 size, bool itmSwap) internal {
        uint128[] memory sizes = new uint128[](ops.length);
        int24[3][] memory lim = new int24[3][](ops.length);
        for (uint256 i; i < ops.length; i++) {
            sizes[i] = size;
            lim[i] = itmSwap
                ? [int24(887_272), int24(-887_272), int24(8_000_000)]
                : [int24(-887_272), int24(887_272), int24(8_000_000)];
        }
        PP.dispatch(ops, fin, sizes, lim, false, 0);
    }

    function _deposit(address who, IERC20 token, CollateralTrackerV2 ct, uint256 amount) internal {
        deal(address(token), who, amount);
        vm.startPrank(who);
        token.approve(address(ct), amount);
        ct.deposit(amount, who);
        vm.stopPrank();
    }

    function _strike(int256 tickOffset) internal view returns (int24) {
        int24 s = int24(int256(PP.getCurrentTick()) + tickOffset);
        return s - (s % 10);
    }

    /// @dev zeroForOne = sell USDC for WETH (ETH price up); otherwise sell WETH (ETH price down).
    function _swap(bool zeroForOne, int256 amountIn) internal {
        V3_POOL.swap(address(this), zeroForOne, amountIn, zeroForOne ? MIN_SQRT : MAX_SQRT, "");
    }

    function uniswapV3SwapCallback(int256 a0, int256 a1, bytes calldata) external {
        require(msg.sender == address(V3_POOL));
        if (a0 > 0) deal(address(USDC), msg.sender, USDC.balanceOf(msg.sender) + uint256(a0));
        if (a1 > 0) deal(address(WETH), msg.sender, WETH.balanceOf(msg.sender) + uint256(a1));
    }

    /// @dev Moves the pool tick to (roughly) `target` and lets the Panoptic oracle catch up.
    function _moveTickTo(int24 target) internal {
        for (uint256 i; i < 40; i++) {
            int24 t = PP.getCurrentTick();
            if (t >= target - 5 && t <= target + 5) break;
            // swap a chunk toward the target, bounded by the target price
            uint160 limit = _sqrtAt(target);
            V3_POOL.swap(address(this), t > target, type(int128).max, limit, "");
        }
        for (uint256 i; i < 40; i++) {
            vm.warp(vm.getBlockTimestamp() + 64);
            vm.roll(vm.getBlockNumber() + 5);
            PP.pokeOracle();
        }
    }

    function _sqrtAt(int24 tick) internal pure returns (uint160) {
        // forge-std has no TickMath; use Panoptic's
        return uint160(_getSqrtRatioAtTick(tick));
    }

    function _getSqrtRatioAtTick(int24 tick) internal pure returns (uint256) {
        return uint256(PanopticMathShim.sqrt(tick));
    }

    // ------------------------------------------------------------------ experiment

    function test_fork_m0_longPutLifecycle() public {
        int24 strike = _strike(1054); // ETH floor ≈ 90% of spot
        TokenId shortPut = _put(strike, 0, 1);
        TokenId longPut = _put(strike, 1, 1);
        TokenId longPutR2 = _put(strike, 1, 2);
        console2.log("current tick", PP.getCurrentTick());
        console2.log("strike tick", strike);

        // seller: 200k USDC collateral, sells 50 ETH of puts
        _deposit(seller, USDC, ct0, 200_000e6);
        vm.prank(seller);
        _dispatch(_list(shortPut), _list(shortPut), 50 ether, false);

        // buyer: 0.25 ETH + 400 USDC collateral, buys 10 ETH of puts
        _deposit(buyer, WETH, ct1, 0.25 ether);
        _deposit(buyer, USDC, ct0, 400e6);
        uint256 a0 = ct0.assetsOf(buyer);
        uint256 a1 = ct1.assetsOf(buyer);
        vm.prank(buyer);
        _dispatch(_list(longPut), _list(longPut), 10 ether, false);
        console2.log("Q2 mint cost USDC (6dp)", a0 - ct0.assetsOf(buyer));
        console2.log("Q2 mint cost WETH (wei)", a1 - ct1.assetsOf(buyer));

        // Q3: a second tokenId on the SAME chunk via optionRatio = 2 is accepted (slot mechanism)
        vm.prank(buyer);
        _dispatch(_list(longPutR2), _list(longPut, longPutR2), 5 ether, false);
        assertEq(PP.numberOfLegs(buyer), 2, "slot via optionRatio");

        // Q3: burn + re-mint the same tokenId in one dispatch (resize)
        uint128[] memory sizes = new uint128[](2);
        sizes[0] = 0; // != held size -> burn
        sizes[1] = 7 ether; // not held any more -> mint
        int24[3][] memory lim = new int24[3][](2);
        lim[0] = [int24(-887_272), int24(887_272), int24(8_000_000)];
        lim[1] = lim[0];
        vm.prank(buyer);
        PP.dispatch(_list(longPutR2, longPutR2), _list(longPut, longPutR2), sizes, lim, false, 0);
        console2.log("Q3 resize in one dispatch: ok");

        // Q5/Q7: premium accrues only in range. Move into range and churn volume.
        int24 tickUpperRange = strike + 480;
        _moveTickTo(strike);
        for (uint256 i; i < 10; i++) {
            _swap(true, 2_000_000e6);
            _swap(false, 1000 ether);
        }
        (, LeftRightUnsigned owed,,,) = PP.getFullPositionsData(buyer, true, _list(longPut, longPutR2));
        console2.log("Q5 owed premium USDC/WETH", owed.rightSlot(), owed.leftSlot());

        // Crash ETH through the bottom of the range (tick above tickUpper), then the buyer burns with ITM swap.
        _moveTickTo(tickUpperRange + 600);
        a0 = ct0.assetsOf(buyer);
        a1 = ct1.assetsOf(buyer);
        vm.prank(buyer);
        _dispatch(_list(longPutR2), _list(longPut), 0, true);
        console2.log("burn ITM (swap): dUSDC", int256(ct0.assetsOf(buyer)) - int256(a0));
        console2.log("burn ITM (swap): dWETH", int256(ct1.assetsOf(buyer)) - int256(a1));

        // Q4: third-party force exercise of the remaining deep-ITM put
        _deposit(exercisor, USDC, ct0, 10_000e6);
        _deposit(exercisor, WETH, ct1, 50 ether);
        a0 = ct0.assetsOf(buyer);
        a1 = ct1.assetsOf(buyer);
        vm.prank(exercisor);
        PP.dispatchFrom(new TokenId[](0), buyer, _list(longPut), new TokenId[](0), LeftRightUnsigned.wrap(0));
        console2.log("force exercise: dUSDC", int256(ct0.assetsOf(buyer)) - int256(a0));
        console2.log("force exercise: dWETH", int256(ct1.assetsOf(buyer)) - int256(a1));
        assertEq(PP.numberOfLegs(buyer), 0);
    }
}

library PanopticMathShim {
    function sqrt(int24 tick) internal pure returns (uint160) {
        return ShimMath.getSqrtRatioAtTick(tick);
    }
}

import {Math as ShimMath} from "panoptic/libraries/Math.sol";
