// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";
import {TokenId} from "panoptic/types/TokenId.sol";
import {IPanopticPool} from "../interfaces/IPanoptic.sol";
import {IWETH} from "../interfaces/IWETH.sol";
import {IProtectedBuyRouter} from "../interfaces/IProtectedBuyRouter.sol";
import {RouterBase} from "./RouterBase.sol";

/// @title ViewModule
/// @notice Read-only views of the Protected Buy Router (positions, buckets, health, parameters).
/// @dev Runs only through the router's delegatecall, on the router's storage.
contract ViewModule is RouterBase {
    constructor(IPanopticPool panopticPool, IERC20 asset, ISignatureTransfer permit2, IWETH weth, address keeperModule)
        RouterBase(panopticPool, asset, permit2, weth, keeperModule)
    {}

    /// @notice The router functions this module serves.
    function routedSelectors() external pure returns (bytes4[] memory s) {
        s = new bytes4[](8);
        s[0] = IProtectedBuyRouter.params.selector;
        s[1] = IProtectedBuyRouter.bucketCount.selector;
        s[2] = IProtectedBuyRouter.getPosition.selector;
        s[3] = IProtectedBuyRouter.getBucket.selector;
        s[4] = IProtectedBuyRouter.positionList.selector;
        s[5] = IProtectedBuyRouter.accountHealthBps.selector;
        s[6] = IProtectedBuyRouter.positionEquityAsset.selector;
        s[7] = IProtectedBuyRouter.positionClaimShares.selector;
    }

    function params() external view onlyDelegated returns (Params memory) {
        return _params;
    }

    function bucketCount() external view onlyDelegated returns (uint256) {
        return _buckets.length - 1;
    }

    function getPosition(uint256 positionId) external view onlyDelegated returns (PositionView memory v) {
        Position storage pos = _positions[positionId];
        v = PositionView({
            owner: ownerOf[positionId],
            bucketId: pos.bucketId,
            legIndex: pos.legIndex,
            mode: pos.mode,
            floorBps: pos.floorBps,
            notional: pos.notional,
            sharesQuote: pos.shares[Q],
            sharesAsset: pos.shares[A],
            claimableQuote: pos.claimable[Q],
            claimableAsset: pos.claimable[A]
        });
    }

    function getBucket(uint32 bucketId) external view onlyDelegated returns (BucketView memory v) {
        Bucket storage b = _buckets[bucketId];
        v = BucketView({
            strike: b.strike,
            status: b.status,
            slotMask: b.slotMask,
            legSize: b.legSize,
            totalNotional: b.totalNotional,
            groupNotional: b.groupNotional,
            accPremium: b.accPremium,
            accPayout: b.accPayout,
            successorTrailing: b.successorTrailing,
            successorFixed: b.successorFixed
        });
    }

    function positionList() external view onlyDelegated returns (uint256[] memory ids) {
        TokenId[] memory list = _positionList;
        assembly ("memory-safe") {
            ids := list
        }
    }

    function accountHealthBps() external view onlyDelegated returns (uint256) {
        return _accountHealthBps();
    }

    function positionEquityAsset(uint256 positionId)
        external
        view
        onlyDelegated
        returns (int256 equity, uint256 maintenance)
    {
        return _equity(positionId);
    }

    function positionClaimShares(uint256 positionId) external view onlyDelegated returns (int256 quote, int256 asset) {
        int256[2] memory net = _netShares(positionId);
        return (net[Q], net[A]);
    }
}
