// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";
import {TokenId} from "panoptic/types/TokenId.sol";
import {IPanopticPool} from "../interfaces/IPanoptic.sol";
import {IWETH} from "../interfaces/IWETH.sol";
import {BucketLib} from "../libraries/BucketLib.sol";
import {IProtectedBuyRouter} from "../interfaces/IProtectedBuyRouter.sol";
import {RouterBase} from "./RouterBase.sol";

/// @title KeeperModule
/// @notice Permissionless upkeep for the Protected Buy Router: reconcile, rehedge, consolidate, checkpoint.
/// @dev Runs only through the router's delegatecall, on the router's storage. Also serves the router's internal
///      reconcile hook (`reconcileInternal`), which is only accepted while the router holds its reentrancy lock. That
///      hook is called by delegatecall to `KEEPER_MODULE`, not routed, so it cannot be reached from outside.
contract KeeperModule is RouterBase {
    using SafeERC20 for IERC20;
    using SafeCast for uint256;
    using SafeCast for int256;

    constructor(IPanopticPool panopticPool, IERC20 asset, ISignatureTransfer permit2, IWETH weth)
        RouterBase(panopticPool, asset, permit2, weth, address(this))
    {}

    /// @notice The router functions this module serves.
    function routedSelectors() external pure returns (bytes4[] memory s) {
        s = new bytes4[](5);
        s[0] = IProtectedBuyRouter.reconcile.selector;
        s[1] = IProtectedBuyRouter.rehedge.selector;
        s[2] = IProtectedBuyRouter.consolidate.selector;
        s[3] = IProtectedBuyRouter.checkpoint.selector;
        s[4] = IProtectedBuyRouter.pokeOracle.selector;
    }

    /// @notice Internal reconcile hook used by the router and the user module before they act.
    function reconcileInternal() external onlyDelegated {
        if (!_reentrancyGuardEntered()) revert Unauthorized();
        _reconcile();
    }

    function _runReconcile() internal override {
        _reconcile();
    }

    function reconcile() external onlyDelegated nonReentrant {
        if (PANOPTIC_POOL.numberOfLegs(address(this)) == _positionList.length) revert NothingToDo();
        _reconcile();
        _payBounty(msg.sender, _params.keeperBounty);
        _snapshot();
    }

    function rehedge(uint32 bucketId) external onlyDelegated nonReentrant returns (uint32 newBucketId) {
        _reconcileIfNeeded();
        Bucket storage b = _buckets[bucketId];
        if (b.status != BucketStatus.EXERCISED && b.status != BucketStatus.UNHEDGED) revert NotHedgeable();
        Params memory P = _params;

        if (block.timestamp >= uint256(b.rehedgeWindowStart) + P.rehedgeWindow) {
            b.rehedgeWindowStart = uint64(block.timestamp);
            b.rehedgeCount = 0;
        }
        if (b.rehedgeCount >= P.maxRehedgesPerWindow) revert RehedgeRateLimited();
        b.rehedgeCount++;

        // close whatever is left of the old bucket; the realized value belongs to all of its holders
        if (b.slotMask != 0) {
            _checkpoint(bucketId);
            int256[2] memory d = _closeAllLegs(bucketId, _keeperLimits(P, true));
            _creditBucket(b, d);
        }

        int24 twap = PANOPTIC_POOL.getTWAP();
        uint8 trailing = uint8(RehedgeMode.TRAILING_PCT);
        uint8 fixed_ = uint8(RehedgeMode.FIXED_FLOOR);
        if (b.groupNotional[trailing] > 0 && b.successorTrailing == 0) {
            newBucketId = _openSuccessor(bucketId, twap + b.floorOffset, RehedgeMode.TRAILING_PCT, P);
        } else if (b.groupNotional[fixed_] > 0 && b.successorFixed == 0) {
            // FIXED_FLOOR: same strike, only once the asset price is back above the whole chunk
            if (!BucketLib.isOutOfTheMoney(b.strike, BucketLib.halfRange(b.width, TICK_SPACING), twap, ASSET_IS_TOKEN0))
            {
                revert NotHedgeable();
            }
            newBucketId = _openSuccessor(bucketId, b.strike, RehedgeMode.FIXED_FLOOR, P);
        } else {
            revert NothingToDo();
        }

        bool fixedWaiting = b.groupNotional[fixed_] > 0 && b.successorFixed == 0;
        _setStatus(bucketId, fixedWaiting ? BucketStatus.UNHEDGED : BucketStatus.MIGRATED);
        _payBounty(msg.sender, P.keeperBounty);
        _snapshot();
    }

    function consolidate(uint32 bucketId) external onlyDelegated nonReentrant {
        _reconcileIfNeeded();
        Bucket storage b = _buckets[bucketId];
        if (b.status != BucketStatus.ACTIVE || _popcount(b.slotMask & 0x0E) < 2) revert NothingToDo();
        _checkpoint(bucketId);
        Params memory P = _params;

        // burn every open leg and re-open the main position at the combined size, in one dispatch
        uint256 n = _popcount(b.slotMask);
        TokenId main = _tokenId(b, 0);
        TokenId[] memory ops = new TokenId[](n + 1);
        uint128[] memory sizes = new uint128[](n + 1);
        int24[3][] memory limits = new int24[3][](n + 1);
        int256[2] memory pend;
        uint256 total;
        uint256 k;
        for (uint256 i; i < LEGS; i++) {
            if (b.slotMask & (1 << i) == 0) continue;
            TokenId t = _tokenId(b, i);
            ops[k] = t;
            limits[k] = _keeperLimits(P, true);
            total += uint256(b.legSize[i]) * (i + 1);
            pend = _addPending(pend, t);
            if (i != 0) _removeFromList(t);
            delete _legs[t];
            b.legSize[i] = 0;
            k++;
        }
        ops[n] = main;
        sizes[n] = total.toUint128();
        limits[n] = _keeperLimits(P, true);
        if (b.slotMask & 1 == 0) _positionList.push(main);

        int256[2] memory d = _dispatch(ops, sizes, limits);
        b.slotMask = 1;
        b.legSize[0] = total.toUint128();
        b.mergeEpoch++;
        _initLeg(main, bucketId, 0);
        _creditBucket(b, _withPending(d, pend));

        _payBounty(msg.sender, P.keeperBounty);
        _snapshot();
        emit Consolidated(bucketId, total.toUint128());
    }

    function checkpoint(uint32 bucketId) external onlyDelegated nonReentrant {
        _reconcileIfNeeded();
        _checkpoint(bucketId);
        _snapshot();
    }

    function pokeOracle() external onlyDelegated {
        PANOPTIC_POOL.pokeOracle();
    }
}
