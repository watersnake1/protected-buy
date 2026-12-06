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

    constructor(IPanopticPool panopticPool, ISignatureTransfer permit2, IWETH weth, address keeperModule)
        RouterBase(panopticPool, permit2, weth, keeperModule)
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

    function topUp(uint256 positionId) external payable onlyDelegated nonReentrant {
        if (msg.value == 0 || _positions[positionId].notional == 0) revert InvalidAmount();
        WETH.deposit{value: msg.value}();
        _positions[positionId].shares[E] += CT_WETH.deposit(msg.value, address(this)).toInt256();
        _snapshot();
        emit ToppedUp(positionId, msg.value);
    }

    function unwind(UnwindParams calldata p)
        external
        payable
        onlyDelegated
        nonReentrant
        returns (uint256 ethOut, uint256 usdcOut)
    {
        if (block.timestamp > p.deadline) revert StaleDeadline();
        _onlyHolder(p.positionId);
        if (p.mode == UnwindMode.SELL_AND_CLOSE ? msg.value != p.amount : msg.value != 0) revert InvalidAmount();
        _reconcileIfNeeded();

        // SELL_AND_CLOSE: the holder's ETH goes into collateral first. If Panoptic settles the burn physically (safe
        // mode disables the in-the-money swap after sharp moves), the put is exercised against it at the strike.
        int256 delivered;
        if (p.mode == UnwindMode.SELL_AND_CLOSE) {
            WETH.deposit{value: msg.value}();
            delivered = CT_WETH.deposit(msg.value, address(this)).toInt256();
        }

        (int256 sU, int256 sE) = _exit(p.positionId, p.amount, p.limits);
        (usdcOut, ethOut) = _payout(sU, sE + delivered);

        if (p.mode == UnwindMode.SELL_AND_CLOSE) {
            // close fully into USDC
            if (ethOut > 0) usdcOut += _swap(address(WETH), address(USDC), ethOut, 0);
            ethOut = 0;
            if (usdcOut < p.minUsdcOut) revert SlippageExceeded();
        }
        _snapshot();

        if (usdcOut > 0) USDC.safeTransfer(msg.sender, usdcOut);
        _sendEth(msg.sender, ethOut);
        emit Unwound(p.positionId, p.amount, p.mode, ethOut, usdcOut);
    }

    function claim(uint256 positionId) external onlyDelegated nonReentrant returns (uint256 eth, uint256 usdc) {
        _onlyHolder(positionId);
        _reconcileIfNeeded();
        _sync(positionId);
        Position storage pos = _positions[positionId];

        int256 cU = _min(pos.claimable[U], pos.shares[U]);
        int256 cE = _min(pos.claimable[E], pos.shares[E]);
        if (cU < 0) cU = 0;
        if (cE < 0) cE = 0;
        if (cU == 0 && cE == 0) revert NothingToDo();

        pos.shares[U] -= cU;
        pos.shares[E] -= cE;
        pos.claimable[U] -= cU;
        pos.claimable[E] -= cE;
        (int256 equity, uint256 maintenance) = _equity(positionId);
        if (equity < maintenance.toInt256()) revert HealthLow();

        (usdc, eth) = _payout(cU, cE);
        _snapshot();
        if (usdc > 0) USDC.safeTransfer(msg.sender, usdc);
        _sendEth(msg.sender, eth);
        emit Claimed(positionId, eth, usdc);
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
        (int256 sU, int256 sE) = _exit(positionId, _positions[positionId].notional, _keeperLimits(P, false));
        (uint256 usdcOut, uint256 ethOut) = _payout(sU, sE);
        uint256 bounty = _payBounty(msg.sender, P.liquidationBounty);
        _snapshot();

        if (usdcOut > 0) USDC.safeTransfer(holder, usdcOut);
        if (ethOut > 0) IERC20(address(WETH)).safeTransfer(holder, ethOut); // WETH: never blocked by a holder's receive
        emit UserLiquidated(positionId, msg.sender, ethOut, usdcOut, bounty);
    }
}
