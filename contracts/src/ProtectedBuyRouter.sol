// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";
import {TokenId} from "panoptic/types/TokenId.sol";
import {LeftRightUnsigned} from "panoptic/types/LeftRight.sol";
import {BucketLib} from "./libraries/BucketLib.sol";
import {IProtectedBuyRouter} from "./interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool} from "./interfaces/IPanoptic.sol";
import {ISwapAdapter} from "./interfaces/ISwapAdapter.sol";
import {IWETH} from "./interfaces/IWETH.sol";
import {RouterBase} from "./router/RouterBase.sol";

/// @title ProtectedBuyRouter
/// @notice Buy spot asset with quote and get a Panoptic V2 long put covering it, in one transaction. All puts live in
/// one Panoptic account owned by this contract; per-user records are kept here and represented by ERC-6909
/// receipts. @dev The full external interface is `IProtectedBuyRouter`. This contract serves entries, admin and views
/// itself and
///      forwards position management to `USER_MODULE`, upkeep to `KEEPER_MODULE` and read-only views to `VIEW_MODULE`
///      (delegatecall, same storage),
///      which keeps each piece under the EIP-170 size limit.
contract ProtectedBuyRouter is RouterBase {
    using SafeERC20 for IERC20;
    using SafeCast for uint256;
    using SafeCast for int256;

    address public immutable USER_MODULE;
    address public immutable VIEW_MODULE;
    /// @notice Cap on the keeper and liquidation bounties, in asset units (set per market: 1 unit of WBTC and of WETH
    ///         are worth very different amounts).
    uint96 public immutable MAX_BOUNTY;

    /// @dev Constructor arguments, grouped to keep the factory's encoding simple.
    struct Init {
        IPanopticPool panopticPool;
        IERC20 asset;
        ISwapAdapter adapter;
        ISignatureTransfer permit2;
        IWETH weth;
        address owner;
        address guardian;
        Params params;
        uint96 maxBounty;
        address userModule;
        address keeperModule;
        address viewModule;
    }

    constructor(Init memory i) RouterBase(i.panopticPool, i.asset, i.permit2, i.weth, i.keeperModule) {
        USER_MODULE = i.userModule;
        VIEW_MODULE = i.viewModule;
        MAX_BOUNTY = i.maxBounty;
        owner = i.owner;
        guardian = i.guardian;
        swapAdapter = i.adapter;
        _checkParams(i.params);
        _params = i.params;
        _buckets.push();

        QUOTE.forceApprove(address(CT_QUOTE), type(uint256).max);
        ASSET.forceApprove(address(CT_ASSET), type(uint256).max);
    }

    receive() external payable {
        if (msg.sender != address(WETH)) revert Unauthorized();
    }

    /// @notice Forward module functions: position management to the user module, everything else to the keeper module.
    fallback() external payable {
        bytes4 sel = msg.sig;
        address module;
        if (
            sel == IProtectedBuyRouter.unwind.selector || sel == IProtectedBuyRouter.claim.selector
                || sel == IProtectedBuyRouter.topUp.selector || sel == IProtectedBuyRouter.setRehedgeMode.selector
                || sel == IProtectedBuyRouter.liquidateUser.selector
        ) {
            module = USER_MODULE;
        } else if (
            sel == IProtectedBuyRouter.getPosition.selector || sel == IProtectedBuyRouter.getBucket.selector
                || sel == IProtectedBuyRouter.positionList.selector
                || sel == IProtectedBuyRouter.positionEquityAsset.selector
                || sel == IProtectedBuyRouter.accountHealthBps.selector || sel == IProtectedBuyRouter.params.selector
                || sel == IProtectedBuyRouter.bucketCount.selector
                || sel == IProtectedBuyRouter.positionClaimShares.selector
        ) {
            module = VIEW_MODULE;
        } else {
            module = KEEPER_MODULE;
        }
        assembly ("memory-safe") {
            calldatacopy(0, 0, calldatasize())
            let ok := delegatecall(gas(), module, 0, calldatasize(), 0, 0)
            returndatacopy(0, 0, returndatasize())
            switch ok
            case 0 { revert(0, returndatasize()) }
            default { return(0, returndatasize()) }
        }
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert Unauthorized();
        _;
    }

    /// @notice Buy the asset with `p.quoteIn` of the quote and open a put under it. Send ETH instead of approving
    ///         the quote when the quote is WETH.
    function protectedBuy(BuyParams calldata p) external payable nonReentrant returns (uint256 positionId) {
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

    function setParams(Params calldata p) external onlyOwner {
        _checkParams(p);
        if ((p.gridSpacing != _params.gridSpacing || p.width != _params.width) && liveBucketCount != 0) {
            revert InvalidParams();
        }
        _params = p;
        emit ParamsUpdated(p);
    }

    function _checkParams(Params memory p) internal view {
        _validateParams(p);
        if (p.keeperBounty > MAX_BOUNTY || p.liquidationBounty > MAX_BOUNTY) revert InvalidParams();
    }

    function setSwapAdapter(ISwapAdapter adapter) external onlyOwner {
        if (address(adapter) == address(0)) revert InvalidParams();
        swapAdapter = adapter;
        emit SwapAdapterUpdated(address(adapter));
    }

    function setOwner(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert InvalidParams();
        owner = newOwner;
        emit OwnerUpdated(newOwner);
    }

    function setGuardian(address newGuardian) external onlyOwner {
        guardian = newGuardian;
        emit GuardianUpdated(newGuardian);
    }

    /// @notice Pause or resume new protected buys. Never blocks unwind, claim or topUp.
    function setEntriesPaused(bool paused) external {
        if (msg.sender != guardian && msg.sender != owner) revert Unauthorized();
        entriesPaused = paused;
        emit EntriesPauseSet(paused);
    }
}
