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

/// @title UserModule
/// @notice Position management for the Protected Buy Router: top up, unwind, claim, rehedge mode, user liquidation.
/// @dev Runs only through the router's delegatecall, on the router's storage.
contract UserModule is RouterBase {
    using SafeERC20 for IERC20;
    using SafeCast for uint256;
    using SafeCast for int256;

    constructor(IPanopticPool panopticPool, IERC20 asset, ISignatureTransfer permit2, IWETH weth, address keeperModule)
        RouterBase(panopticPool, asset, permit2, weth, keeperModule)
    {}

    /// @notice The router functions this module serves.
    function routedSelectors() external pure returns (bytes4[] memory s) {
        s = new bytes4[](5);
        s[0] = IProtectedBuyRouter.topUp.selector;
        s[1] = IProtectedBuyRouter.unwind.selector;
        s[2] = IProtectedBuyRouter.claim.selector;
        s[3] = IProtectedBuyRouter.setRehedgeMode.selector;
        s[4] = IProtectedBuyRouter.liquidateUser.selector;
    }

    /// @notice Add `amount` of the asset to a position's reserve: sent as ETH when the asset is WETH, else approved.
    function topUp(uint256 positionId, uint256 amount) external payable onlyDelegated nonReentrant {
        if (amount == 0 || _positions[positionId].notional == 0) revert InvalidAmount();
        _pull(ASSET, amount);
        _positions[positionId].shares[A] += CT_ASSET.deposit(amount, address(this)).toInt256();
        _snapshot();
        emit ToppedUp(positionId, amount);
    }

    function unwind(UnwindParams calldata p)
        external
        payable
        onlyDelegated
        nonReentrant
        returns (uint256 assetOut, uint256 quoteOut)
    {
        if (block.timestamp > p.deadline) revert StaleDeadline();
        _onlyHolder(p.positionId);
        if (p.mode != UnwindMode.SELL_AND_CLOSE && msg.value != 0) revert InvalidAmount();
        _reconcileIfNeeded();

        // SELL_AND_CLOSE: the holder's asset (`amount` of it, as ETH when the asset is WETH, else approved) goes into
        // collateral first. If Panoptic settles the burn physically (safe mode disables the in-the-money swap after
        // sharp moves), the put is exercised against it at the strike.
        int256 delivered;
        if (p.mode == UnwindMode.SELL_AND_CLOSE) {
            _pull(ASSET, p.amount);
            delivered = CT_ASSET.deposit(p.amount, address(this)).toInt256();
        }

        (int256 sQ, int256 sA) = _exit(p.positionId, p.amount, p.limits);
        (quoteOut, assetOut) = _payout(sQ, sA + delivered);

        if (p.mode == UnwindMode.SELL_AND_CLOSE) {
            // close fully into quote
            if (assetOut > 0) quoteOut += _swap(address(ASSET), address(QUOTE), assetOut, 0);
            assetOut = 0;
            if (quoteOut < p.minQuoteOut) revert SlippageExceeded();
        }
        _snapshot();

        _send(QUOTE, msg.sender, quoteOut);
        _send(ASSET, msg.sender, assetOut);
        emit Unwound(p.positionId, p.amount, p.mode, assetOut, quoteOut);
    }

    function claim(uint256 positionId) external onlyDelegated nonReentrant returns (uint256 asset, uint256 quote) {
        _onlyHolder(positionId);
        _reconcileIfNeeded();
        _sync(positionId);
        Position storage pos = _positions[positionId];

        int256 cQ = _min(pos.claimable[Q], pos.shares[Q]);
        int256 cA = _min(pos.claimable[A], pos.shares[A]);
        if (cQ < 0) cQ = 0;
        if (cA < 0) cA = 0;
        if (cQ == 0 && cA == 0) revert NothingToDo();

        pos.shares[Q] -= cQ;
        pos.shares[A] -= cA;
        pos.claimable[Q] -= cQ;
        pos.claimable[A] -= cA;
        (int256 equity, uint256 maintenance) = _equity(positionId);
        if (equity < maintenance.toInt256()) revert HealthLow();

        (quote, asset) = _payout(cQ, cA);
        _snapshot();
        _send(QUOTE, msg.sender, quote);
        _send(ASSET, msg.sender, asset);
        emit Claimed(positionId, asset, quote);
    }

    function setRehedgeMode(uint256 positionId, RehedgeMode mode) external onlyDelegated nonReentrant {
        _onlyHolder(positionId);
        _reconcileIfNeeded();
        _sync(positionId);
        Position storage pos = _positions[positionId];
        Bucket storage b = _buckets[pos.bucketId];
        if (b.status != BucketStatus.ACTIVE) revert NotHedgeable();
        b.groupNotional[uint8(pos.mode)] -= pos.notional;
        b.groupNotional[uint8(mode)] += pos.notional;
        pos.mode = mode;
        _snapshot();
        emit RehedgeModeSet(positionId, mode);
    }

    function liquidateUser(uint256 positionId) external onlyDelegated nonReentrant {
        _reconcileIfNeeded();
        _sync(positionId);
        (int256 equity, uint256 maintenance) = _equity(positionId);
        if (equity >= maintenance.toInt256()) revert NotLiquidatable();
        Params memory P = _params;

        address holder = ownerOf[positionId];
        (int256 sQ, int256 sA) = _exit(positionId, _positions[positionId].notional, _keeperLimits(P, false));
        (uint256 quoteOut, uint256 assetOut) = _payout(sQ, sA);
        uint256 bounty = _payBounty(msg.sender, P.liquidationBounty);
        _snapshot();

        if (quoteOut > 0) QUOTE.safeTransfer(holder, quoteOut);
        if (assetOut > 0) ASSET.safeTransfer(holder, assetOut); // ERC-20 (WETH, not ETH): never blocked by a receive
        // hook
        emit UserLiquidated(positionId, msg.sender, assetOut, quoteOut, bounty);
    }
}
