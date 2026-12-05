// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";
import {IProtectedBuyRouter} from "../interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool} from "../interfaces/IPanoptic.sol";
import {IWETH} from "../interfaces/IWETH.sol";
import {RouterBase} from "./RouterBase.sol";

/// @title BuyModule
/// @notice Entries into the Protected Buy Router: `protectedBuy`.
/// @dev Runs only through the router's delegatecall, on the router's storage. Kept out of the router so that the
///      router itself is only routing, admin and receipts, and every piece of market logic can be replaced.
contract BuyModule is RouterBase {
    using SafeCast for uint256;
    using SafeCast for int256;

    constructor(IPanopticPool panopticPool, ISignatureTransfer permit2, IWETH weth)
        RouterBase(panopticPool, permit2, weth)
    {}

    /// @notice The router functions this module serves.
    function routedSelectors() external pure returns (bytes4[] memory s) {
        s = new bytes4[](1);
        s[0] = IProtectedBuyRouter.protectedBuy.selector;
    }

    function protectedBuy(BuyParams calldata p) external onlyDelegated nonReentrant returns (uint256 positionId) {
        if (entriesPaused) revert EntriesPaused();
        if (block.timestamp > p.deadline) revert StaleDeadline();
        Params memory P = _params;
        if (p.reserveBps < P.minReserveBps || p.reserveBps > P.maxReserveBps) revert ReserveOutOfBounds();
        if (p.floorBps < MIN_FLOOR_BPS || p.floorBps > MAX_FLOOR_BPS) revert FloorOutOfBounds();
        if (p.minCoverageBps == 0 || p.minCoverageBps > BPS || p.usdcIn == 0) revert InvalidParams();
        _reconcileIfNeeded();

        // 1-2. pull USDC, keep the USDC part of the reserve, swap the rest for ETH
        _pullUsdc(p);
        uint256 reserveUsdc = (p.usdcIn * p.reserveBps * P.usdcReserveShareBps) / (BPS * BPS);
        uint256 ethOut = _swap(address(USDC), address(WETH), p.usdcIn - reserveUsdc, p.minEthOut);
        uint256 reserveEth = (ethOut * p.reserveBps * (BPS - P.usdcReserveShareBps)) / (BPS * BPS);

        // 4. bucket and slot
        (uint32 bucketId, uint256 legIndex) = _selectBucket(p.floorBps, P);
        Bucket storage b = _buckets[bucketId];
        _checkpoint(bucketId);

        // 5. reserves into Panoptic collateral
        int256[2] memory shares;
        if (reserveUsdc > 0) shares[U] = CT_USDC.deposit(reserveUsdc, address(this)).toInt256();
        if (reserveEth > 0) shares[E] = CT_WETH.deposit(reserveEth, address(this)).toInt256();

        // 6. coverage ladder; the entry commission is charged to this position
        (uint128 notional, uint16 coverageBps, int256[2] memory cost) =
            _openCoverage(bucketId, legIndex, ethOut, p.minCoverageBps, p.putLimits);
        shares[U] += cost[U];
        shares[E] += cost[E];

        // 7. partial coverage: release the surplus ETH reserve
        uint256 surplusEth;
        if (notional < ethOut) {
            surplusEth = reserveEth - (reserveEth * notional) / ethOut;
            if (surplusEth > 0) shares[E] -= _withdraw(E, surplusEth, address(this)).toInt256();
        }

        // insurance fee, in WETH shares
        int256 fee = CT_WETH.convertToShares((uint256(notional) * P.insuranceFeeBps) / BPS).toInt256();
        shares[E] -= fee;
        insurance[E] += fee;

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

        // 10. spot ETH to the user, last
        _sendEth(msg.sender, ethOut - reserveEth + surplusEth);

        emit ProtectedBuy(
            positionId,
            msg.sender,
            p.usdcIn,
            ethOut,
            reserveEth - surplusEth,
            reserveUsdc,
            notional,
            bucketId,
            b.strike,
            coverageBps
        );
    }
}
