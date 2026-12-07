// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";
import {IProtectedBuyRouter} from "../interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool} from "../interfaces/IPanoptic.sol";
import {IWETH} from "../interfaces/IWETH.sol";
import {RouterBase} from "./RouterBase.sol";

/// @title BuyModule
/// @notice Entries into the Protected Buy Router: `protectedBuy`.
/// @dev Runs only through the router's delegatecall, on the router's storage. Kept out of the router implementation
///      to keep it well under the EIP-170 size limit.
contract BuyModule is RouterBase {
    using SafeCast for uint256;
    using SafeCast for int256;

    constructor(IPanopticPool panopticPool, IERC20 asset, ISignatureTransfer permit2, IWETH weth, address keeperModule)
        RouterBase(panopticPool, asset, permit2, weth, keeperModule)
    {}

    /// @notice The router functions this module serves.
    function routedSelectors() external pure returns (bytes4[] memory s) {
        s = new bytes4[](1);
        s[0] = IProtectedBuyRouter.protectedBuy.selector;
    }

    /// @notice Buy the asset with `p.quoteIn` of the quote and open a put under it. Send ETH instead of approving
    ///         the quote when the quote is WETH.
    function protectedBuy(BuyParams calldata p)
        external
        payable
        onlyDelegated
        nonReentrant
        returns (uint256 positionId)
    {
        if (entriesPaused) revert EntriesPaused();
        if (block.timestamp > p.deadline) revert StaleDeadline();
        Params memory P = _params;
        if (p.reserveBps < P.minReserveBps || p.reserveBps > P.maxReserveBps) revert ReserveOutOfBounds();
        if (p.floorBps < MIN_FLOOR_BPS || p.floorBps > MAX_FLOOR_BPS) revert FloorOutOfBounds();
        if (p.minCoverageBps == 0 || p.minCoverageBps > BPS || p.quoteIn == 0) revert InvalidParams();
        _reconcileIfNeeded();

        // 1-2. pull quote, keep the quote part of the reserve, swap the rest for asset
        _pullQuote(p);
        uint256 reserveQuote = (p.quoteIn * p.reserveBps * P.quoteReserveShareBps) / (BPS * BPS);
        uint256 assetOut = _swap(address(QUOTE), address(ASSET), p.quoteIn - reserveQuote, p.minAssetOut);
        uint256 reserveAsset = (assetOut * p.reserveBps * (BPS - P.quoteReserveShareBps)) / (BPS * BPS);

        // 4. bucket and slot
        (uint32 bucketId, uint256 legIndex) = _selectBucket(p.floorBps, P);
        Bucket storage b = _buckets[bucketId];
        _checkpoint(bucketId);

        // 5. reserves into Panoptic collateral
        int256[2] memory shares;
        if (reserveQuote > 0) shares[Q] = CT_QUOTE.deposit(reserveQuote, address(this)).toInt256();
        if (reserveAsset > 0) shares[A] = CT_ASSET.deposit(reserveAsset, address(this)).toInt256();

        // 6. coverage ladder; the entry commission is charged to this position
        (uint128 notional, uint16 coverageBps, int256[2] memory cost) =
            _openCoverage(bucketId, legIndex, assetOut, p.minCoverageBps, p.putLimits);
        shares[Q] += cost[Q];
        shares[A] += cost[A];

        // 7. partial coverage: release the surplus asset reserve
        uint256 surplusAsset;
        if (notional < assetOut) {
            surplusAsset = reserveAsset - (reserveAsset * notional) / assetOut;
            if (surplusAsset > 0) shares[A] -= _withdraw(A, surplusAsset, address(this)).toInt256();
        }

        // insurance fee, in asset shares
        int256 fee = CT_ASSET.convertToShares((uint256(notional) * P.insuranceFeeBps) / BPS).toInt256();
        shares[A] -= fee;
        insurance[A] += fee;

        // 8-9. record and receipt
        positionId = nextPositionId++;
        Position storage pos = _positions[positionId];
        pos.bucketId = bucketId;
        pos.legIndex = uint8(legIndex);
        pos.mergeEpoch = b.mergeEpoch;
        pos.mode = p.mode;
        pos.floorBps = p.floorBps;
        pos.notional = notional;
        pos.shares = shares;
        pos.premSnap = b.accPremium;
        pos.paySnap = b.accPayout;
        b.totalNotional += notional;
        b.groupNotional[uint8(p.mode)] += notional;
        _mint(msg.sender, positionId, 1);

        if (_accountHealthBps() < P.minHealthBps) revert HealthLow();
        _snapshot();

        // 10. spot asset to the user, last
        _send(ASSET, msg.sender, assetOut - reserveAsset + surplusAsset);

        emit ProtectedBuy(
            positionId,
            msg.sender,
            p.quoteIn,
            assetOut,
            reserveAsset - surplusAsset,
            reserveQuote,
            notional,
            bucketId,
            b.strike,
            coverageBps
        );
    }
}
