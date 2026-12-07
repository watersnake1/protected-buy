// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

// OpenZeppelin
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ERC6909} from "@openzeppelin/contracts/token/ERC6909/ERC6909.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
// Permit2
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";
// Panoptic V2
import {TokenId} from "panoptic/types/TokenId.sol";
import {LeftRightUnsigned, LeftRightSigned} from "panoptic/types/LeftRight.sol";
import {PositionBalance} from "panoptic/types/PositionBalance.sol";
import {RiskParameters} from "panoptic/types/RiskParameters.sol";
// Local
import {IProtectedBuyRouterTypes} from "../interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool, ICollateralTracker, ISFPM} from "../interfaces/IPanoptic.sol";
import {ISwapAdapter} from "../interfaces/ISwapAdapter.sol";
import {IWETH} from "../interfaces/IWETH.sol";
import {BucketLib} from "../libraries/BucketLib.sol";
import {AccountingLib} from "../libraries/AccountingLib.sol";

/// @title RouterBase
/// @notice Storage, immutables and shared logic of the Protected Buy Router. The router and its modules all inherit
///         this contract; the modules run through `delegatecall` on the router's storage.
/// @dev One router serves one Panoptic market. The asset is the token bought and protected (WETH on the USDC/WETH
///      market); the quote is the market's other token, paid in and paid out by the puts. When either is WETH the
///      router takes and pays native ETH for it.
///      Accounting model (see docs/implementation-notes.md):
///      - Every amount the router holds in Panoptic is a CollateralTracker share balance, in two tokens (quote, asset).
///      - Premium is charged to users as it accrues: `checkpoint` reads the SFPM long-premium accumulators of each leg
///        and adds the owed amount (plus Panoptic's premium commission) to the bucket's premium accumulator. When
///        Panoptic actually takes the premium (router burn/settle, or a third-party settlement) users are unaffected.
///      - Share changes caused by the router's own dispatches are attributed explicitly: to the user who caused them
///        (entry commission, own unwind) or to the whole bucket (consolidate, rehedge).
///      - Share changes caused by third parties (force exercise, liquidation) are found by `reconcile`, which compares
///        the share balance against the snapshot taken at the end of the previous router action.
///      - The insurance fund is a signed share balance per token. It collects entry fees, pays keeper bounties and
///        absorbs cross-token and insolvency deficits at exit.
///      Storage layout must stay identical across the router and the modules: add state only here.
///      The router runs behind an OpenZeppelin TransparentUpgradeableProxy, so this layout must also stay compatible
///      with every live proxy: append new variables at the end, never reorder, retype or remove one, and never add
///      fields to `Bucket` (it is stored in an array; put new per-bucket data in a new mapping). Fields may be
///      appended to `Leg` and `Position`, which live in mappings. `pnpm check:layout` compares the layout with the
///      committed snapshot. State is set in `initialize`, never in a constructor or a declaration: those run on the
///      implementation, not on the proxy.
abstract contract RouterBase is IProtectedBuyRouterTypes, ERC6909, ReentrancyGuardTransient {
    using SafeERC20 for IERC20;
    using SafeCast for uint256;
    using SafeCast for int256;
    using AccountingLib for int256;

    // ------------------------------------------------------------------ constants

    uint256 internal constant Q = 0; // quote index
    uint256 internal constant A = 1; // asset index
    uint256 internal constant BPS = 10_000;
    uint256 internal constant LEGS = 4; // legs per bucket
    uint256 internal constant MAX_LIVE_BUCKETS = 6;
    uint256 internal constant MAX_ACCOUNT_LEGS = 26; // Panoptic RiskEngine maxLegs
    uint256 internal constant RESERVED_LEGS = 2; // kept free for consolidate / rehedge
    int24 internal constant MAX_TICK = 887_272;
    int24 internal constant MAX_SPREAD_LIMIT = 8_388_607; // int24 max; Panoptic caps it at its own maxSpread

    // hard bounds on owner-settable parameters
    uint16 internal constant HARD_MIN_RESERVE_BPS = 200;
    uint16 internal constant HARD_MAX_RESERVE_BPS = 2000;
    uint16 internal constant MIN_FLOOR_BPS = 7500;
    uint16 internal constant MAX_FLOOR_BPS = 10_000;

    // ------------------------------------------------------------------ immutables

    IPanopticPool public immutable PANOPTIC_POOL;
    ICollateralTracker public immutable CT_QUOTE;
    ICollateralTracker public immutable CT_ASSET;
    ISFPM internal immutable SFPM;
    IERC20 public immutable ASSET;
    IERC20 public immutable QUOTE;
    IWETH public immutable WETH; // native-ETH wrapper: ETH is taken and paid for whichever side is WETH
    ISignatureTransfer public immutable PERMIT2;
    bool public immutable ASSET_IS_TOKEN0;
    int24 public immutable TICK_SPACING;
    uint64 internal immutable POOL_ID;
    uint8 internal immutable VEGOID;
    uint256 internal immutable QUOTE_TOKEN_TYPE;
    address internal immutable SELF; // this deployment; modules refuse direct calls
    address public immutable KEEPER_MODULE; // reconcile logic, reached by delegatecall from the other modules

    // ------------------------------------------------------------------ storage

    struct Bucket {
        int24 strike;
        int24 width;
        int24 floorOffset; // strike - tick at creation, reused by TRAILING_PCT rehedges
        BucketStatus status;
        uint8 slotMask; // bit i set = leg i (optionRatio i + 1) is open
        uint32 mergeEpoch;
        uint32 successorTrailing;
        uint32 successorFixed;
        uint32 rehedgeCount;
        uint64 rehedgeWindowStart;
        uint128[4] legSize; // Panoptic positionSize per leg; notional of leg i = legSize[i] * (i + 1)
        uint128 totalNotional;
        uint128[3] groupNotional; // by RehedgeMode
        int256[2] accPremium; // shares owed per 1e18 notional (positive = owed by holders)
        int256[2] accPayout; // shares credited per 1e18 notional (signed)
        int256[4] trailingSnap; // entry snapshots for migrants: premium Q/A, payout Q/A
        int256[4] fixedSnap;
    }

    struct Leg {
        uint32 bucketId;
        uint8 index;
        uint128 acc0; // last SFPM long-premium accumulators (pool token order)
        uint128 acc1;
        uint128 pendingQ; // premium Panoptic considers owed but unsettled, at the last checkpoint
        uint128 pendingA;
    }

    struct Position {
        uint32 bucketId;
        uint8 legIndex;
        uint32 mergeEpoch;
        RehedgeMode mode;
        uint16 floorBps;
        uint128 notional;
        int256[2] shares; // net claim in CollateralTracker shares, as of the last crystallization
        int256[2] claimable; // realized payouts (net of costs) not yet claimed; part of `shares`
        int256[2] premSnap;
        int256[2] paySnap;
    }

    Params internal _params;
    address public owner; // TimelockController
    address public guardian; // may pause new entries without delay
    bool public entriesPaused;
    ISwapAdapter public swapAdapter;

    Bucket[] internal _buckets; // index 0 is a sentinel
    mapping(int24 strike => uint32 bucketId) public liveBucketAt;
    uint256 public liveBucketCount;

    TokenId[] internal _positionList; // mirrors the router's Panoptic position list
    mapping(TokenId => Leg) internal _legs;

    mapping(uint256 positionId => Position) internal _positions;
    mapping(uint256 positionId => address) public ownerOf;
    uint256 public nextPositionId; // set to 1 by `initialize`

    int256[2] public insurance; // signed share balances [quote, asset]
    uint256[2] internal _lastShares; // share balances at the end of the last router action

    // ------------------------------------------------------------------ construction

    /// @param asset One of the market's two tokens: the token users buy and protect. The other is the quote.
    constructor(
        IPanopticPool panopticPool,
        IERC20 asset,
        ISignatureTransfer permit2,
        IWETH weth,
        address keeperModule
    ) {
        PANOPTIC_POOL = panopticPool;
        ICollateralTracker ct0 = panopticPool.collateralToken0();
        ICollateralTracker ct1 = panopticPool.collateralToken1();
        if (address(asset) == address(0)) revert InvalidParams(); // native-currency (v4) markets are not supported
        if (ct0.asset() == address(asset)) {
            ASSET_IS_TOKEN0 = true;
            (CT_ASSET, CT_QUOTE) = (ct0, ct1);
        } else if (ct1.asset() == address(asset)) {
            (CT_QUOTE, CT_ASSET) = (ct0, ct1);
        } else {
            revert InvalidParams();
        }
        ASSET = asset;
        QUOTE = IERC20(CT_QUOTE.asset());
        WETH = weth;
        PERMIT2 = permit2;
        SFPM = panopticPool.SFPM();
        TICK_SPACING = panopticPool.tickSpacing();
        POOL_ID = panopticPool.poolId();
        VEGOID = uint8(POOL_ID >> 40);
        QUOTE_TOKEN_TYPE = ASSET_IS_TOKEN0 ? 1 : 0;
        SELF = address(this);
        KEEPER_MODULE = keeperModule;
    }

    /// @dev Module entry points only run through the router's delegatecall.
    modifier onlyDelegated() {
        if (address(this) == SELF) revert NotDelegated();
        _;
    }

    /// @dev Bring the router's records in line with Panoptic before acting. Overridden in the keeper module, which
    ///      holds the reconcile logic; everywhere else it delegates to that module.
    function _runReconcile() internal virtual {
        (bool ok, bytes memory ret) = KEEPER_MODULE.delegatecall(abi.encodeWithSignature("reconcileInternal()"));
        if (!ok) {
            assembly ("memory-safe") {
                revert(add(ret, 0x20), mload(ret))
            }
        }
    }

    function _onlyHolder(uint256 positionId) internal view {
        if (ownerOf[positionId] != msg.sender) revert NotPositionOwner();
    }

    /// @dev Take `amount` of `token` from the caller: native ETH when `token` is WETH and ETH came with the call,
    ///      otherwise an ERC-20 transfer (needs an approval).
    function _pull(IERC20 token, uint256 amount) internal {
        if (msg.value == 0) {
            token.safeTransferFrom(msg.sender, address(this), amount);
        } else {
            if (address(token) != address(WETH) || msg.value != amount) revert InvalidAmount();
            WETH.deposit{value: amount}();
        }
    }

    /// @dev Pay `amount` of `token` to `to`, unwrapping WETH to native ETH.
    function _send(IERC20 token, address to, uint256 amount) internal {
        if (amount == 0) return;
        if (address(token) != address(WETH)) return token.safeTransfer(to, amount);
        WETH.withdraw(amount);
        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert EthTransferFailed();
    }

    function _pullQuote(BuyParams calldata p) internal {
        if (p.permit.length == 0) return _pull(QUOTE, p.quoteIn);
        if (msg.value != 0) revert InvalidAmount();
        (ISignatureTransfer.PermitTransferFrom memory permit, bytes memory signature) =
            abi.decode(p.permit, (ISignatureTransfer.PermitTransferFrom, bytes));
        if (permit.permitted.token != address(QUOTE)) revert InvalidParams();
        PERMIT2.permitTransferFrom(
            permit,
            ISignatureTransfer.SignatureTransferDetails({to: address(this), requestedAmount: p.quoteIn}),
            msg.sender,
            signature
        );
    }

    function _swap(address tokenIn, address tokenOut, uint256 amountIn, uint256 minOut)
        internal
        returns (uint256 amountOut)
    {
        IERC20(tokenIn).forceApprove(address(swapAdapter), amountIn);
        uint256 before = IERC20(tokenOut).balanceOf(address(this));
        swapAdapter.swapExactIn(tokenIn, tokenOut, amountIn, minOut, address(this));
        amountOut = IERC20(tokenOut).balanceOf(address(this)) - before;
        if (amountOut < minOut) revert SlippageExceeded();
    }

    /// @dev Spec §4 step 4: snap the target strike to the grid; use the live bucket there, open a new one, or join a
    ///      live neighbour one grid step away.
    function _selectBucket(uint16 floorBps, Params memory P) internal returns (uint32 id, uint256 legIndex) {
        int24 tick = PANOPTIC_POOL.getCurrentTick();
        int24 target = tick + BucketLib.tickOffsetForBps(floorBps, ASSET_IS_TOKEN0);
        int24 strike = BucketLib.snap(target, P.gridSpacing);
        int24 half = BucketLib.halfRange(P.width, TICK_SPACING);
        if (_positionList.length >= MAX_ACCOUNT_LEGS - RESERVED_LEGS) revert GridFull();

        id = liveBucketAt[strike];
        if (id == 0 && liveBucketCount < MAX_LIVE_BUCKETS) {
            if (!BucketLib.isOutOfTheMoney(strike, half, tick, ASSET_IS_TOKEN0)) revert StrikeInRange();
            return (_newBucket(strike, P.width, strike - tick), 0);
        }
        if (id == 0) {
            // grid full: nearest live neighbour within one step (prefer the side closer to the target)
            int24 first = target >= strike ? strike + P.gridSpacing : strike - P.gridSpacing;
            int24 second = target >= strike ? strike - P.gridSpacing : strike + P.gridSpacing;
            id = liveBucketAt[first];
            if (id == 0) id = liveBucketAt[second];
            if (id == 0) revert GridFull();
        }
        Bucket storage b = _buckets[id];
        if (!BucketLib.isOutOfTheMoney(b.strike, BucketLib.halfRange(b.width, TICK_SPACING), tick, ASSET_IS_TOKEN0)) {
            revert StrikeInRange();
        }
        legIndex = _freeSlot(b);
    }

    function _newBucket(int24 strike, int24 width, int24 floorOffset) internal returns (uint32 id) {
        id = _buckets.length.toUint32();
        Bucket storage b = _buckets.push();
        b.strike = strike;
        b.width = width;
        b.floorOffset = floorOffset;
        b.status = BucketStatus.ACTIVE;
        liveBucketAt[strike] = id;
        liveBucketCount++;
        emit BucketStatusChanged(id, BucketStatus.ACTIVE);
    }

    function _freeSlot(Bucket storage b) internal view returns (uint256) {
        for (uint256 i; i < LEGS; i++) {
            if (b.slotMask & (1 << i) == 0) return i;
        }
        revert BucketBusy();
    }

    /// @dev Spec §4 step 6: try 100/75/50/25% of `assetOut`, stopping below `minCoverageBps`.
    function _openCoverage(
        uint32 bucketId,
        uint256 legIndex,
        uint256 assetOut,
        uint16 minCoverageBps,
        int24[3] calldata putLimits
    ) internal returns (uint128 notional, uint16 coverageBps, int256[2] memory cost) {
        Bucket storage b = _buckets[bucketId];
        TokenId t = _tokenId(b, legIndex);
        uint256 ratio = legIndex + 1;
        _positionList.push(t);
        TokenId[] memory finalList = _positionList;
        TokenId[] memory ops = new TokenId[](1);
        ops[0] = t;
        int24[3][] memory limits = new int24[3][](1);
        limits[0] = putLimits;
        uint128[] memory sizes = new uint128[](1);

        uint16[4] memory rungs = [uint16(10_000), 7500, 5000, 2500];
        for (uint256 r; r < 4; r++) {
            if (rungs[r] < minCoverageBps) break;
            uint128 size = ((assetOut * rungs[r]) / BPS / ratio).toUint128();
            if (size == 0) continue;
            sizes[0] = size;
            (uint256 u0, uint256 e0) = _sharesHeld();
            try PANOPTIC_POOL.dispatch(ops, finalList, sizes, limits, false, 0) {
                (uint256 u1, uint256 e1) = _sharesHeld();
                cost[Q] = u1.toInt256() - u0.toInt256();
                cost[A] = e1.toInt256() - e0.toInt256();
                b.legSize[legIndex] = size;
                b.slotMask |= uint8(1 << legIndex);
                _initLeg(t, bucketId, legIndex);
                return ((uint256(size) * ratio).toUint128(), rungs[r], cost);
            } catch {}
        }
        revert InsufficientCoverage();
    }

    /// @dev Closes `amount` of a position's protection. Returns the shares released to the holder (signed).
    function _exit(uint256 positionId, uint128 amount, int24[3] memory limits) internal returns (int256 sQ, int256 sA) {
        _sync(positionId);
        Position storage pos = _positions[positionId];
        uint128 notional = pos.notional;
        if (amount == 0 || amount > notional) revert InvalidAmount();
        Bucket storage b = _buckets[pos.bucketId];

        uint128 removed = amount;
        int256[2] memory own;
        if (b.slotMask != 0) {
            // the bucket still holds legs (ACTIVE, or EXERCISED before rehedge): take this position's share off them
            uint256 li = pos.mergeEpoch == b.mergeEpoch ? pos.legIndex : 0;
            own = _shrinkBucket(pos.bucketId, li, amount, limits);
        }

        // release the proportional part of the position's claim, plus the realized value of its own burn
        int256[2] memory rel;
        for (uint256 k; k < 2; k++) {
            rel[k] = removed == notional ? pos.shares[k] : pos.shares[k].scale(removed, notional);
            pos.shares[k] -= rel[k];
            pos.claimable[k] -= removed == notional ? pos.claimable[k] : pos.claimable[k].scale(removed, notional);
            rel[k] += own[k];
        }
        pos.notional = notional - removed;
        b.totalNotional -= removed;
        b.groupNotional[uint8(pos.mode)] -= removed;

        if (pos.notional == 0) {
            // dust left by rounding goes to the insurance fund
            insurance[Q] += pos.shares[Q];
            insurance[A] += pos.shares[A];
            address holder = ownerOf[positionId];
            delete _positions[positionId];
            _burn(holder, positionId, 1);
        }
        return (rel[Q], rel[A]);
    }

    /// @dev Remove `amount` of asset notional from a bucket's legs, starting with leg `preferred` (the position's own
    /// slot) and continuing with the others; each touched leg is burned and, if anything is left, re-opened smaller in
    ///      the same dispatch. All legs of a bucket are the same chunk, so the realized value per unit of notional is
    ///      the same whichever leg is used. Every share change is attributed to the caller's position, after adding
    /// back the burned legs' pending premium (already charged to the bucket through the accumulators). `limits` are
    ///      [low, high, spread]; ticks are inverted here so in-the-money amounts settle in quote.
    function _shrinkBucket(uint32 bucketId, uint256 preferred, uint128 amount, int24[3] memory limits)
        internal
        returns (int256[2] memory d)
    {
        Bucket storage b = _buckets[bucketId];
        int24[3] memory itm = [limits[1], limits[0], limits[2]];
        TokenId[] memory ops = new TokenId[](2 * LEGS);
        uint128[] memory sizes = new uint128[](2 * LEGS);
        int24[3][] memory lims = new int24[3][](2 * LEGS);
        int256[2] memory pend;
        uint256 n;
        uint256 reopened; // bitmask of legs burned and re-opened smaller
        uint256 remaining = amount;
        for (uint256 j; j <= LEGS && remaining > 0; j++) {
            uint256 li = j == 0 ? preferred : j - 1;
            if ((j > 0 && li == preferred) || b.slotMask & (1 << li) == 0) continue;
            TokenId t = _tokenId(b, li);
            uint256 ratio = li + 1;
            uint256 legNotional = uint256(b.legSize[li]) * ratio;
            uint256 take = remaining < legNotional ? remaining : legNotional;
            uint128 newSize = ((legNotional - take) / ratio).toUint128();
            remaining -= take;

            pend = _addPending(pend, t);
            ops[n] = t;
            lims[n++] = itm;
            if (newSize > 0) {
                ops[n] = t;
                sizes[n] = newSize;
                lims[n++] = itm;
                reopened |= 1 << li;
            } else {
                _removeFromList(t);
                delete _legs[t];
                b.slotMask &= ~uint8(1 << li);
            }
            b.legSize[li] = newSize;
        }
        if (n == 0) return d;
        assembly ("memory-safe") {
            mstore(ops, n)
            mstore(sizes, n)
            mstore(lims, n)
        }
        d = _withPending(_dispatch(ops, sizes, lims), pend);

        // re-opened legs restart their premium accounting, like Panoptic's own snapshot
        for (uint256 li; li < LEGS; li++) {
            if (reopened & (1 << li) != 0) _initLeg(_tokenId(b, li), bucketId, li);
        }
        if (b.slotMask == 0 && b.status == BucketStatus.ACTIVE) _retireBucket(bucketId, BucketStatus.MIGRATED);
    }

    /// @dev Turn signed share claims into token amounts held by the router. A negative claim in one token is covered
    ///      from the other at the oracle price, with the insurance fund as counterparty; what cannot be covered is
    ///      absorbed by the insurance fund.
    function _payout(int256 sQ, int256 sA) internal returns (uint256 quote, uint256 asset) {
        int24 twap = PANOPTIC_POOL.getTWAP();
        // 1. a negative claim in one token is settled against the other token's claim (or absorbed)
        if (sQ < 0) {
            insurance[Q] += sQ;
            if (sA > 0) {
                int256 take = _min(_convertShares(Q, uint256(-sQ), twap).toInt256(), sA);
                sA -= take;
                insurance[A] += take;
            }
            sQ = 0;
        }
        if (sA < 0) {
            insurance[A] += sA;
            if (sQ > 0) {
                int256 take = _min(_convertShares(A, uint256(-sA), twap).toInt256(), sQ);
                sQ -= take;
                insurance[Q] += take;
            }
            sA = 0;
        }
        // 2. the router may hold less of a token than is owed in it (a physically settled force exercise swaps the
        //    router's asset for quote): pay the shortfall in the other token at the oracle price; the fund keeps the
        //    claim on the short token
        uint256 heldQ = _spendable(Q);
        uint256 heldA = _spendable(A);
        if (uint256(sA) > heldA) {
            uint256 shortA = uint256(sA) - heldA;
            uint256 inQ = _convertShares(A, shortA, twap);
            sA = heldA.toInt256();
            sQ += inQ.toInt256();
            insurance[A] += shortA.toInt256();
            insurance[Q] -= inQ.toInt256();
        } else if (uint256(sQ) > heldQ) {
            uint256 shortQ = uint256(sQ) - heldQ;
            uint256 inA = _convertShares(Q, shortQ, twap);
            sQ = heldQ.toInt256();
            sA += inA.toInt256();
            insurance[Q] += shortQ.toInt256();
            insurance[A] -= inA.toInt256();
        }
        if (sQ > 0) quote = _withdrawShares(Q, uint256(sQ));
        if (sA > 0) asset = _withdrawShares(A, uint256(sA));
    }

    /// @dev Shares of token `k` worth the same as `shares` of the other token, at `tick`.
    function _convertShares(uint256 k, uint256 shares, int24 tick) internal view returns (uint256) {
        if (k == Q) {
            uint256 asset = BucketLib.quoteToAsset(CT_QUOTE.convertToAssets(shares), tick, ASSET_IS_TOKEN0);
            return CT_ASSET.convertToShares(asset);
        }
        uint256 quote = BucketLib.assetToQuote(CT_ASSET.convertToAssets(shares), tick, ASSET_IS_TOKEN0);
        return CT_QUOTE.convertToShares(quote);
    }

    /// @dev Shares of token `k` the router can withdraw (one share kept back for Panoptic's round-up on withdraw).
    function _spendable(uint256 k) internal view returns (uint256) {
        uint256 held = _ct(k).balanceOf(address(this));
        return held > 1 ? held - 1 : 0;
    }

    function _withdrawShares(uint256 k, uint256 shares) internal returns (uint256 assets) {
        assets = _ct(k).convertToAssets(shares);
        if (assets > 0) _withdraw(k, assets, address(this));
    }

    function _withdraw(uint256 k, uint256 assets, address receiver) internal returns (uint256 sharesBurned) {
        TokenId[] memory list = _positionList;
        sharesBurned = _ct(k).withdraw(assets, receiver, address(this), list, false);
    }

    function _payBounty(address to, uint256 amount) internal returns (uint256 paid) {
        if (amount == 0 || insurance[A] <= 0) return 0;
        uint256 shares = CT_ASSET.convertToShares(amount);
        uint256 cap = _spendable(A);
        if (uint256(insurance[A]) < cap) cap = uint256(insurance[A]);
        if (shares > cap) {
            shares = cap;
            amount = CT_ASSET.convertToAssets(shares);
        }
        if (amount == 0) return 0;
        insurance[A] -= _withdraw(A, amount, to).toInt256();
        return amount;
    }

    function _tokenId(Bucket storage b, uint256 legIndex) internal view returns (TokenId) {
        return BucketLib.putTokenId(POOL_ID, b.strike, b.width, legIndex, ASSET_IS_TOKEN0);
    }

    /// @dev Router-initiated dispatch against the current `_positionList` (already updated to the final list).
    ///      Returns the change in the router's share balances.
    function _dispatch(TokenId[] memory ops, uint128[] memory sizes, int24[3][] memory limits)
        internal
        returns (int256[2] memory d)
    {
        (uint256 u0, uint256 e0) = _sharesHeld();
        PANOPTIC_POOL.dispatch(ops, _positionList, sizes, limits, false, 0);
        (uint256 u1, uint256 e1) = _sharesHeld();
        d[Q] = u1.toInt256() - u0.toInt256();
        d[A] = e1.toInt256() - e0.toInt256();
    }

    /// @dev Burn every open leg of a bucket (inverted limits: ITM amounts are swapped into quote). Returns the share
    ///      change with the legs' pending premium added back.
    function _closeAllLegs(uint32 bucketId, int24[3] memory limits) internal returns (int256[2] memory d) {
        Bucket storage b = _buckets[bucketId];
        uint256 n = _popcount(b.slotMask);
        TokenId[] memory ops = new TokenId[](n);
        uint128[] memory sizes = new uint128[](n);
        int24[3][] memory lims = new int24[3][](n);
        int256[2] memory pend;
        uint256 k;
        for (uint256 i; i < LEGS; i++) {
            if (b.slotMask & (1 << i) == 0) continue;
            TokenId t = _tokenId(b, i);
            ops[k] = t;
            lims[k++] = limits;
            pend = _addPending(pend, t);
            _removeFromList(t);
            delete _legs[t];
            b.legSize[i] = 0;
        }
        d = _withPending(_dispatch(ops, sizes, lims), pend);
        b.slotMask = 0;
        _retireBucket(bucketId, b.status);
    }

    /// @dev Open the successor bucket for one rehedge group of `oldId` at `targetTick` (snapped to the grid).
    function _openSuccessor(uint32 oldId, int24 targetTick, RehedgeMode group, Params memory P)
        internal
        returns (uint32 sid)
    {
        Bucket storage old = _buckets[oldId];
        uint128 notional = old.groupNotional[uint8(group)];
        int24 tick = PANOPTIC_POOL.getCurrentTick();
        int24 strike = BucketLib.snap(targetTick, P.gridSpacing);
        if (_positionList.length >= MAX_ACCOUNT_LEGS) revert GridFull();

        uint256 li;
        sid = liveBucketAt[strike];
        if (sid == 0) {
            if (liveBucketCount >= MAX_LIVE_BUCKETS) revert GridFull();
            if (!BucketLib.isOutOfTheMoney(strike, BucketLib.halfRange(P.width, TICK_SPACING), tick, ASSET_IS_TOKEN0)) {
                revert StrikeInRange();
            }
            sid = _newBucket(strike, P.width, old.floorOffset);
        } else {
            li = _freeSlot(_buckets[sid]);
            _checkpoint(sid);
        }
        Bucket storage s = _buckets[sid];

        uint128 size = (uint256(notional) / (li + 1)).toUint128();
        TokenId t = _tokenId(s, li);
        _positionList.push(t);
        TokenId[] memory ops = new TokenId[](1);
        uint128[] memory sizes = new uint128[](1);
        int24[3][] memory lims = new int24[3][](1);
        ops[0] = t;
        sizes[0] = size;
        lims[0] = _keeperLimits(P, false);
        int256[2] memory cost = _dispatch(ops, sizes, lims);
        s.legSize[li] = size;
        s.slotMask |= uint8(1 << li);
        _initLeg(t, sid, li);

        // Migrants enter the successor at its current accumulators, shifted so that they alone pay the opening cost.
        int256[4] memory snap = [
            s.accPremium[Q],
            s.accPremium[A],
            s.accPayout[Q] - cost[Q].perNotional(notional),
            s.accPayout[A] - cost[A].perNotional(notional)
        ];
        if (group == RehedgeMode.TRAILING_PCT) {
            old.trailingSnap = snap;
            old.successorTrailing = sid;
        } else {
            old.fixedSnap = snap;
            old.successorFixed = sid;
        }
        s.totalNotional += notional;
        s.groupNotional[uint8(group)] += notional;
        old.totalNotional -= notional;
        old.groupNotional[uint8(group)] = 0;
        emit Rehedged(oldId, sid, notional, strike);
    }

    function _retireBucket(uint32 bucketId, BucketStatus status) internal {
        Bucket storage b = _buckets[bucketId];
        if (liveBucketAt[b.strike] == bucketId) {
            delete liveBucketAt[b.strike];
            liveBucketCount--;
        }
        _setStatus(bucketId, status);
    }

    function _setStatus(uint32 bucketId, BucketStatus status) internal {
        if (_buckets[bucketId].status != status) {
            _buckets[bucketId].status = status;
            emit BucketStatusChanged(bucketId, status);
        }
    }

    function _initLeg(TokenId t, uint32 bucketId, uint256 index) internal {
        (uint128 a0, uint128 a1) = _readAccumulators(t);
        _legs[t] = Leg({bucketId: bucketId, index: uint8(index), acc0: a0, acc1: a1, pendingQ: 0, pendingA: 0});
    }

    function _removeFromList(TokenId t) internal {
        uint256 n = _positionList.length;
        for (uint256 i; i < n; i++) {
            if (TokenId.unwrap(_positionList[i]) == TokenId.unwrap(t)) {
                _positionList[i] = _positionList[n - 1];
                _positionList.pop();
                return;
            }
        }
    }

    function _creditBucket(Bucket storage b, int256[2] memory d) internal {
        if (b.totalNotional == 0) {
            insurance[Q] += d[Q];
            insurance[A] += d[A];
            return;
        }
        b.accPayout[Q] += d[Q].perNotional(b.totalNotional);
        b.accPayout[A] += d[A].perNotional(b.totalNotional);
    }

    function _keeperLimits(Params memory P, bool itmSwap) internal view returns (int24[3] memory) {
        int24 twap = PANOPTIC_POOL.getTWAP();
        int24 lo = twap - P.keeperTickTolerance;
        int24 hi = twap + P.keeperTickTolerance;
        return itmSwap ? [hi, lo, MAX_SPREAD_LIMIT] : [lo, hi, MAX_SPREAD_LIMIT];
    }

    function _readAccumulators(TokenId t) internal view returns (uint128 a0, uint128 a1) {
        (int24 tl, int24 tu) = t.asTicks(0);
        (a0, a1) = SFPM.getAccountPremium(
            PANOPTIC_POOL.poolKey(),
            address(PANOPTIC_POOL),
            QUOTE_TOKEN_TYPE,
            tl,
            tu,
            PANOPTIC_POOL.getCurrentTick(),
            1,
            VEGOID
        );
    }

    /// @dev Premium a leg accrued since its last checkpoint, in token amounts [quote, asset]. Advances the leg's
    ///      accumulator snapshot.
    function _accrueLeg(TokenId t, uint128 size) internal returns (uint256[2] memory owed) {
        Leg storage l = _legs[t];
        (uint128 a0, uint128 a1) = _readAccumulators(t);
        uint256 liq = BucketLib.legLiquidity(t, size);
        uint256 d0 = a0 > l.acc0 ? ((uint256(a0) - l.acc0) * liq) >> 64 : 0;
        uint256 d1 = a1 > l.acc1 ? ((uint256(a1) - l.acc1) * liq) >> 64 : 0;
        if (a0 > l.acc0) l.acc0 = a0;
        if (a1 > l.acc1) l.acc1 = a1;
        (owed[Q], owed[A]) = ASSET_IS_TOKEN0 ? (d1, d0) : (d0, d1);
    }

    function _premiumFeeBps() internal view returns (uint256) {
        (RiskParameters rp,) = PANOPTIC_POOL.getRiskParameters(0);
        return rp.premiumFee();
    }

    /// @dev Accrue premium for every open leg of a bucket into its premium accumulator, then refresh each leg's
    ///      pending (unsettled) premium from Panoptic.
    function _checkpoint(uint32 bucketId) internal {
        _accrueBucket(bucketId);
        _refreshPending(bucketId);
    }

    function _accrueBucket(uint32 bucketId) internal {
        Bucket storage b = _buckets[bucketId];
        if (b.slotMask == 0) return;
        uint256[2] memory owed;
        for (uint256 i; i < LEGS; i++) {
            if (b.slotMask & (1 << i) == 0) continue;
            uint256[2] memory d = _accrueLeg(_tokenId(b, i), b.legSize[i]);
            owed[Q] += d[Q];
            owed[A] += d[A];
        }
        if (owed[Q] == 0 && owed[A] == 0) return;
        uint256 fee = _premiumFeeBps();
        int256 sQ = CT_QUOTE.convertToShares((owed[Q] * (BPS + fee)) / BPS).toInt256();
        int256 sA = CT_ASSET.convertToShares((owed[A] * (BPS + fee)) / BPS).toInt256();
        if (b.totalNotional == 0) {
            insurance[Q] -= sQ;
            insurance[A] -= sA;
        } else {
            b.accPremium[Q] += sQ.perNotional(b.totalNotional);
            b.accPremium[A] += sA.perNotional(b.totalNotional);
        }
    }

    function _refreshPending(uint32 bucketId) internal {
        Bucket storage b = _buckets[bucketId];
        uint256 n = _popcount(b.slotMask);
        if (n == 0) return;
        TokenId[] memory legs = new TokenId[](n);
        uint256 k;
        for (uint256 i; i < LEGS; i++) {
            if (b.slotMask & (1 << i) != 0) legs[k++] = _tokenId(b, i);
        }
        _storePending(legs);
    }

    function _storePending(TokenId[] memory legs) internal {
        if (legs.length == 0) return;
        (,,,, LeftRightSigned[] memory net) = PANOPTIC_POOL.getFullPositionsData(address(this), true, legs);
        for (uint256 i; i < legs.length; i++) {
            (int256 u, int256 e) = _splitSigned(net[i]);
            Leg storage l = _legs[legs[i]];
            l.pendingQ = u < 0 ? uint256(-u).toUint128() : 0;
            l.pendingA = e < 0 ? uint256(-e).toUint128() : 0;
        }
    }

    /// @dev Pending premium of `t` (incl. Panoptic's premium commission), in assets, added to `acc`.
    function _addPending(int256[2] memory acc, TokenId t) internal view returns (int256[2] memory) {
        Leg storage l = _legs[t];
        uint256 fee = _premiumFeeBps();
        acc[Q] += ((uint256(l.pendingQ) * (BPS + fee)) / BPS).toInt256();
        acc[A] += ((uint256(l.pendingA) * (BPS + fee)) / BPS).toInt256();
        return acc;
    }

    /// @dev Add pending premium (assets) back to a share delta, converting at the current share price.
    function _withPending(int256[2] memory d, int256[2] memory pendAssets) internal view returns (int256[2] memory) {
        d[Q] += CT_QUOTE.convertToShares(uint256(pendAssets[Q])).toInt256();
        d[A] += CT_ASSET.convertToShares(uint256(pendAssets[A])).toInt256();
        return d;
    }

    function _reconcileIfNeeded() internal {
        if (PANOPTIC_POOL.numberOfLegs(address(this)) != _positionList.length) _runReconcile();
    }

    /// @dev Spec §10. Find legs a third party closed (force exercise or liquidation), estimate the premium that was
    ///      paid out of the router's balance since the last snapshot, and credit the rest of the share change to the
    ///      affected buckets, split by intrinsic value at the oracle tick.
    function _reconcile() internal {
        uint256 n = _positionList.length;
        TokenId[] memory removed = new TokenId[](n);
        uint256 nRemoved;
        for (uint256 i; i < n; i++) {
            TokenId t = _positionList[i];
            if (!_isHeld(t)) removed[nRemoved++] = t;
        }

        // premium the removed legs paid at their burn: pending at the last checkpoint + accrued since
        uint256 fee = _premiumFeeBps();
        uint256[2] memory paid;
        uint256[] memory weight = new uint256[](nRemoved);
        uint256 totalWeight;
        int24 twap = PANOPTIC_POOL.getTWAP();
        for (uint256 j; j < nRemoved; j++) {
            Leg storage l = _legs[removed[j]];
            Bucket storage b = _buckets[l.bucketId];
            uint256[2] memory acc = _accrueLeg(removed[j], b.legSize[l.index]);
            paid[Q] += ((acc[Q] + l.pendingQ) * (BPS + fee)) / BPS;
            paid[A] += ((acc[A] + l.pendingA) * (BPS + fee)) / BPS;
            // accrued premium is owed by the bucket's holders like any other
            if (b.totalNotional > 0) {
                b.accPremium[
                    Q
                ] += CT_QUOTE.convertToShares((acc[Q] * (BPS + fee)) / BPS).toInt256().perNotional(b.totalNotional);
                b.accPremium[
                    A
                ] += CT_ASSET.convertToShares((acc[A] * (BPS + fee)) / BPS).toInt256().perNotional(b.totalNotional);
            }
            uint256 legNotional = uint256(b.legSize[l.index]) * (l.index + 1);
            weight[j] = BucketLib.intrinsicQuote(legNotional, b.strike, twap, ASSET_IS_TOKEN0);
            totalWeight += weight[j];
        }
        if (totalWeight == 0) {
            for (uint256 j; j < nRemoved; j++) {
                Leg storage l = _legs[removed[j]];
                weight[j] = uint256(_buckets[l.bucketId].legSize[l.index]) * (l.index + 1);
                totalWeight += weight[j];
            }
        }

        (uint256 u, uint256 e) = _sharesHeld();
        int256[2] memory payout;
        payout[Q] = u.toInt256() - _lastShares[Q].toInt256() + CT_QUOTE.convertToShares(paid[Q]).toInt256();
        payout[A] = e.toInt256() - _lastShares[A].toInt256() + CT_ASSET.convertToShares(paid[A]).toInt256();

        uint256[] memory ids = new uint256[](nRemoved);
        for (uint256 j; j < nRemoved; j++) {
            TokenId t = removed[j];
            ids[j] = TokenId.unwrap(t);
            Leg memory l = _legs[t];
            Bucket storage b = _buckets[l.bucketId];
            if (totalWeight > 0) {
                int256[2] memory share;
                share[Q] = payout[Q].scale(weight[j], totalWeight);
                share[A] = payout[A].scale(weight[j], totalWeight);
                _creditBucket(b, share);
            }
            b.legSize[l.index] = 0;
            b.slotMask &= ~uint8(1 << l.index);
            _removeFromList(t);
            delete _legs[t];
            if (b.status == BucketStatus.ACTIVE) {
                // stop new entries; rehedge closes what is left and re-opens protection
                if (liveBucketAt[b.strike] == l.bucketId) {
                    delete liveBucketAt[b.strike];
                    liveBucketCount--;
                }
                _setStatus(l.bucketId, BucketStatus.EXERCISED);
            }
        }
        if (nRemoved == 0) {
            insurance[Q] += payout[Q];
            insurance[A] += payout[A];
        }

        // pending premium of the surviving legs may have been settled by third parties too
        _storePending(_positionList);
        _snapshot();
        emit Reconciled(ids, payout[Q], payout[A]);
    }

    function _isHeld(TokenId t) internal view returns (bool) {
        TokenId[] memory one = new TokenId[](1);
        one[0] = t;
        try PANOPTIC_POOL.getFullPositionsData(address(this), false, one) returns (
            LeftRightUnsigned,
            LeftRightUnsigned,
            PositionBalance[] memory,
            LeftRightUnsigned[] memory,
            LeftRightSigned[] memory
        ) {
            return true;
        } catch {
            return false;
        }
    }

    function _snapshot() internal {
        (_lastShares[Q], _lastShares[A]) = _sharesHeld();
    }

    /// @dev Bring a position up to date: accrue its bucket, crystallize its claim, and follow successor pointers left
    /// by rehedges (spec §10, lazy migration).
    function _sync(uint256 positionId) internal {
        Position storage pos = _positions[positionId];
        if (pos.notional == 0) revert InvalidAmount();
        while (true) {
            Bucket storage b = _buckets[pos.bucketId];
            if (b.slotMask != 0) _checkpoint(pos.bucketId);
            _crystallize(pos, b);

            uint32 succ;
            int256[4] memory snap;
            if (pos.mode == RehedgeMode.TRAILING_PCT && b.successorTrailing != 0) {
                (succ, snap) = (b.successorTrailing, b.trailingSnap);
            } else if (pos.mode == RehedgeMode.FIXED_FLOOR && b.successorFixed != 0) {
                (succ, snap) = (b.successorFixed, b.fixedSnap);
            } else {
                break;
            }
            pos.bucketId = succ;
            pos.legIndex = 0;
            pos.mergeEpoch = type(uint32).max; // never matches: migrants are attributed to the main leg
            pos.premSnap = [snap[0], snap[1]];
            pos.paySnap = [snap[2], snap[3]];
        }
    }

    function _crystallize(Position storage pos, Bucket storage b) internal {
        for (uint256 k; k < 2; k++) {
            int256 prem = AccountingLib.claimOf(pos.notional, b.accPremium[k] - pos.premSnap[k]);
            int256 pay = AccountingLib.claimOf(pos.notional, b.accPayout[k] - pos.paySnap[k]);
            pos.shares[k] += pay - prem;
            pos.claimable[k] += pay;
            pos.premSnap[k] = b.accPremium[k];
            pos.paySnap[k] = b.accPayout[k];
        }
    }

    /// @dev Position equity in asset at the oracle tick, including accruals not yet crystallized (as of the bucket's
    /// last checkpoint). Maintenance applies only while the position is hedged.
    function _equity(uint256 positionId) internal view returns (int256 equity, uint256 maintenance) {
        int256[2] memory net = _netShares(positionId);
        Bucket storage b = _buckets[_positions[positionId].bucketId];
        int24 twap = PANOPTIC_POOL.getTWAP();
        int256 asset = _sharesToAssets(CT_ASSET, net[A]);
        int256 quote = _sharesToAssets(CT_QUOTE, net[Q]);
        int256 quoteInAsset = BucketLib.quoteToAsset(_abs(quote), twap, ASSET_IS_TOKEN0).toInt256();
        equity = asset + (quote < 0 ? -quoteInAsset : quoteInAsset);
        if (b.status == BucketStatus.ACTIVE) {
            maintenance = (uint256(_positions[positionId].notional) * _params.maintenanceBps) / BPS;
        }
    }

    /// @dev A position's claim in shares [quote, asset], including accruals not yet crystallized (as of its bucket's
    /// last checkpoint; successor buckets left by a rehedge are not followed).
    function _netShares(uint256 positionId) internal view returns (int256[2] memory net) {
        Position storage pos = _positions[positionId];
        Bucket storage b = _buckets[pos.bucketId];
        for (uint256 k; k < 2; k++) {
            net[k] = pos.shares[k] + AccountingLib.claimOf(pos.notional, b.accPayout[k] - pos.paySnap[k])
                - AccountingLib.claimOf(pos.notional, b.accPremium[k] - pos.premSnap[k]);
        }
    }

    /// @dev Keep `ownerOf` in step with the receipt (spec §11: protection moves with the receipt).
    function _update(address from, address to, uint256 id, uint256 amount) internal override {
        super._update(from, to, id, amount);
        if (amount > 0) ownerOf[id] = to;
    }

    /// @dev Router account health at the oracle tick: collateral value over Panoptic's requirement, in bps.
    function _accountHealthBps() internal view returns (uint256) {
        TokenId[] memory list = _positionList;
        if (list.length == 0) return type(uint256).max;
        (,,, LeftRightUnsigned[] memory req,) = PANOPTIC_POOL.getFullPositionsData(address(this), false, list);
        uint256 rQ;
        uint256 rA;
        for (uint256 i; i < req.length; i++) {
            (uint256 u, uint256 e) = _split(req[i]);
            rQ += u;
            rA += e;
        }
        int24 twap = PANOPTIC_POOL.getTWAP();
        uint256 requirement = rQ + BucketLib.assetToQuote(rA, twap, ASSET_IS_TOKEN0);
        if (requirement == 0) return type(uint256).max;
        uint256 collateral = CT_QUOTE.assetsOf(address(this))
            + BucketLib.assetToQuote(CT_ASSET.assetsOf(address(this)), twap, ASSET_IS_TOKEN0);
        return (collateral * BPS) / requirement;
    }

    function _validateParams(Params memory p) internal view {
        bool ok = p.minReserveBps >= HARD_MIN_RESERVE_BPS && p.minReserveBps <= p.maxReserveBps
            && p.maxReserveBps <= HARD_MAX_RESERVE_BPS && p.quoteReserveShareBps >= 1000
            && p.quoteReserveShareBps <= 9000 && p.insuranceFeeBps <= 50 && p.maintenanceBps >= 50
            && p.maintenanceBps < p.minReserveBps && p.minHealthBps >= BPS && p.minHealthBps <= 3 * BPS
            && p.maxRehedgesPerWindow >= 1 && p.maxRehedgesPerWindow <= 10 && p.rehedgeWindow >= 1 hours
            && p.rehedgeWindow <= 7 days && p.gridSpacing >= TICK_SPACING && p.gridSpacing <= 2000
            && p.gridSpacing % TICK_SPACING == 0 && p.width > 0 && p.width <= 4095 && (p.width * TICK_SPACING) % 2 == 0
            && (p.width * TICK_SPACING) / 2 <= 2000 && p.keeperTickTolerance >= 10 && p.keeperTickTolerance <= 1000;
        if (!ok) revert InvalidParams();
    }

    function _ct(uint256 k) internal view returns (ICollateralTracker) {
        return k == Q ? CT_QUOTE : CT_ASSET;
    }

    function _sharesHeld() internal view returns (uint256 u, uint256 e) {
        u = CT_QUOTE.balanceOf(address(this));
        e = CT_ASSET.balanceOf(address(this));
    }

    function _split(LeftRightUnsigned x) internal view returns (uint256 u, uint256 e) {
        (u, e) = ASSET_IS_TOKEN0 ? (x.leftSlot(), x.rightSlot()) : (x.rightSlot(), x.leftSlot());
    }

    function _splitSigned(LeftRightSigned x) internal view returns (int256 u, int256 e) {
        (u, e) = ASSET_IS_TOKEN0 ? (x.leftSlot(), x.rightSlot()) : (x.rightSlot(), x.leftSlot());
    }

    function _sharesToAssets(ICollateralTracker ct, int256 shares) internal view returns (int256) {
        int256 a = ct.convertToAssets(_abs(shares)).toInt256();
        return shares < 0 ? -a : a;
    }

    function _popcount(uint8 x) internal pure returns (uint256 c) {
        for (; x != 0; x &= x - 1) {
            c++;
        }
    }

    function _min(int256 a, int256 b) internal pure returns (int256) {
        return a < b ? a : b;
    }

    function _abs(int256 x) internal pure returns (uint256) {
        return x >= 0 ? uint256(x) : uint256(-x);
    }
}
