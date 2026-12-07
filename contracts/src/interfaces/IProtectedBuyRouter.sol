// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title Protected Buy Router: types, events and errors
/// @notice Swap quote for spot asset and open a Panoptic V2 long put covering it, in one transaction.
/// @dev Based on protected-buy-router-spec.md draft v0.1; see docs/implementation-notes.md for where the code differs.
interface IProtectedBuyRouterTypes {
    // ------------------------------------------------------------------ types

    enum BucketStatus {
        NONE, // unused bucket id
        ACTIVE, // legs open, protection live
        EXERCISED, // at least one leg was force-closed or liquidated; waiting for rehedge
        UNHEDGED, // legs closed; some holders wait for a FIXED_FLOOR rehedge
        MIGRATED // closed for good; holders moved to successors or kept their payouts
    }

    enum RehedgeMode {
        NONE,
        TRAILING_PCT,
        FIXED_FLOOR
    }

    enum UnwindMode {
        RETURN_RESERVE,
        SELL_AND_CLOSE
    }

    struct BuyParams {
        uint256 quoteIn;
        uint256 minAssetOut;
        uint16 reserveBps; // share of the purchase kept as margin reserve, default 500
        uint16 floorBps; // put strike as a share of the post-swap price, default 9000
        uint16 minCoverageBps; // smallest acceptable coverage ladder rung, default 5000
        int24[3] putLimits; // tick low, tick high, max spread (passed to Panoptic dispatch)
        RehedgeMode mode; // default TRAILING_PCT
        uint256 deadline;
        bytes permit; // optional Permit2 SignatureTransfer payload: abi.encode(PermitTransferFrom, signature)
    }

    struct UnwindParams {
        uint256 positionId;
        uint128 amount; // asset notional to unwind
        UnwindMode mode;
        int24[3] limits; // tick low, tick high, max spread for the burn/re-mint
        uint256 minQuoteOut; // SELL_AND_CLOSE only: minimum total quote returned
        uint256 deadline;
    }

    /// @notice Router parameters, settable by the owner (timelock) within hard-coded bounds.
    struct Params {
        uint16 minReserveBps;
        uint16 maxReserveBps;
        uint16 quoteReserveShareBps; // part of the reserve kept in quote (Panoptic charges commission and premium in
        // it)
        uint16 insuranceFeeBps; // charged on notional at entry
        uint16 maintenanceBps; // per-position equity floor, share of notional
        uint16 minHealthBps; // protectedBuy reverts below this account health (collateral / requirement)
        uint16 maxRehedgesPerWindow;
        uint32 rehedgeWindow;
        int24 gridSpacing; // strike grid step in ticks
        int24 width; // Panoptic width of every leg
        int24 keeperTickTolerance; // tick band around the oracle for keeper-initiated dispatches
        uint96 keeperBounty; // asset paid from the insurance fund per successful keeper action
        uint96 liquidationBounty; // asset paid from the insurance fund per liquidateUser
    }

    struct PositionView {
        address owner;
        uint32 bucketId;
        uint8 legIndex;
        RehedgeMode mode;
        uint16 floorBps;
        uint128 notional;
        int256 sharesQuote; // CollateralTracker shares, net of crystallized premium and payouts
        int256 sharesAsset;
        int256 claimableQuote;
        int256 claimableAsset;
    }

    struct BucketView {
        int24 strike;
        BucketStatus status;
        uint8 slotMask;
        uint128[4] legSize;
        uint128 totalNotional;
        uint128[3] groupNotional;
        int256[2] accPremium; // [quote, asset] shares per 1e18 notional
        int256[2] accPayout;
        uint32 successorTrailing;
        uint32 successorFixed;
    }

    // ------------------------------------------------------------------ events

    event ProtectedBuy(
        uint256 indexed positionId,
        address indexed owner,
        uint256 quoteIn,
        uint256 assetOut,
        uint256 reserveAsset,
        uint256 reserveQuote,
        uint256 notional,
        uint32 indexed bucketId,
        int24 strikeTick,
        uint16 coverageBps
    );
    event Unwound(uint256 indexed positionId, uint128 amount, UnwindMode mode, uint256 assetOut, uint256 quoteOut);
    event ToppedUp(uint256 indexed positionId, uint256 amount);
    event Claimed(uint256 indexed positionId, uint256 asset, uint256 quote);
    event UserLiquidated(
        uint256 indexed positionId,
        address indexed liquidator,
        uint256 assetReturned,
        uint256 quoteReturned,
        uint256 bounty
    );
    event Reconciled(uint256[] removedTokenIds, int256 payoutQuoteShares, int256 payoutAssetShares);
    event Rehedged(uint32 indexed oldBucketId, uint32 indexed newBucketId, uint256 notional, int24 newStrikeTick);
    event Consolidated(uint32 indexed bucketId, uint128 newSize);
    event BucketStatusChanged(uint32 indexed bucketId, BucketStatus status);
    event RehedgeModeSet(uint256 indexed positionId, RehedgeMode mode);
    event ParamsUpdated(Params params);
    event SwapAdapterUpdated(address adapter);
    event EntriesPauseSet(bool paused);
    event OwnerUpdated(address owner);
    event GuardianUpdated(address guardian);

    // ------------------------------------------------------------------ errors

    error GridFull();
    error BucketBusy();
    error InsufficientCoverage();
    error ReserveOutOfBounds();
    error FloorOutOfBounds();
    error StrikeInRange();
    error HealthLow();
    error NotPositionOwner();
    error StaleDeadline();
    error SlippageExceeded();
    error RehedgeRateLimited();
    error NotLiquidatable();
    error EntriesPaused();
    error Unauthorized();
    error InvalidParams();
    error InvalidAmount();
    error NothingToDo();
    error NotHedgeable();
    error EthTransferFailed();
    error NotDelegated();
    error UnknownFunction();
    error InvalidModule(address module);
}

/// @title Router module
/// @notice What a router implementation checks of its modules when it is deployed.
interface IRouterModule {
    /// @notice The router functions this module serves; the router forwards them here by delegatecall.
    function routedSelectors() external pure returns (bytes4[] memory);

    /// @notice The market and asset the module was built for; they must match the router's.
    function PANOPTIC_POOL() external view returns (address);

    function ASSET() external view returns (address);

    function WETH() external view returns (address);

    function PERMIT2() external view returns (address);

    /// @notice The keeper module this module sends the internal reconcile hook to.
    function KEEPER_MODULE() external view returns (address);
}

/// @title Protected Buy Router: external interface
/// @dev Served by a TransparentUpgradeableProxy. Its implementation serves some of these functions itself and forwards
///      the rest to its modules (same storage).
interface IProtectedBuyRouter is IProtectedBuyRouterTypes {
    // ------------------------------------------------------------------ user functions

    /// @notice Buy the asset with the quote and open a put under it. Payable only when the quote is WETH.
    function protectedBuy(BuyParams calldata p) external payable returns (uint256 positionId);

    /// @notice Add `amount` of the asset to a position's reserve (as ETH when the asset is WETH, else approved).
    function topUp(uint256 positionId, uint256 amount) external payable;

    /// @notice SELL_AND_CLOSE takes `p.amount` of the asset from the caller (as ETH when it is WETH, else approved).
    function unwind(UnwindParams calldata p) external payable returns (uint256 assetOut, uint256 quoteOut);

    function claim(uint256 positionId) external returns (uint256 asset, uint256 quote);

    function setRehedgeMode(uint256 positionId, RehedgeMode mode) external;

    // ------------------------------------------------------------------ keeper functions

    function reconcile() external;

    function rehedge(uint32 bucketId) external returns (uint32 newBucketId);

    function consolidate(uint32 bucketId) external;

    function checkpoint(uint32 bucketId) external;

    function liquidateUser(uint256 positionId) external;

    function pokeOracle() external;

    // ------------------------------------------------------------------ views

    function getPosition(uint256 positionId) external view returns (PositionView memory);

    function getBucket(uint32 bucketId) external view returns (BucketView memory);

    function positionList() external view returns (uint256[] memory);

    function positionEquityAsset(uint256 positionId) external view returns (int256 equity, uint256 maintenance);

    function accountHealthBps() external view returns (uint256);

    /// @notice A position's claim in CollateralTracker shares, including accruals since its last crystallization.
    function positionClaimShares(uint256 positionId) external view returns (int256 quote, int256 asset);

    function params() external view returns (Params memory);

    function bucketCount() external view returns (uint256);

    function insurance(uint256 index) external view returns (int256);

    function ownerOf(uint256 positionId) external view returns (address);

    /// @notice Next position id to be minted; ids are sequential from 1.
    function nextPositionId() external view returns (uint256);

    function liveBucketAt(int24 strike) external view returns (uint32);

    function entriesPaused() external view returns (bool);

    function PANOPTIC_POOL() external view returns (address);

    function CT_QUOTE() external view returns (address);

    function CT_ASSET() external view returns (address);

    /// @notice The token users buy and protect.
    function ASSET() external view returns (address);

    /// @notice The token users pay with; the puts settle in it.
    function QUOTE() external view returns (address);

    function ASSET_IS_TOKEN0() external view returns (bool);

    /// @notice Native-ETH wrapper: ETH is taken and paid for whichever of the asset and quote is WETH.
    function WETH() external view returns (address);

    function PERMIT2() external view returns (address);

    function MAX_BOUNTY() external view returns (uint96);

    function swapAdapter() external view returns (address);

    // ------------------------------------------------------------------ admin

    function setParams(Params calldata p) external;

    function setSwapAdapter(address adapter) external;

    function setOwner(address newOwner) external;

    function setGuardian(address newGuardian) external;

    function setEntriesPaused(bool paused) external;

    // ------------------------------------------------------------------ implementation

    // The router is an OpenZeppelin TransparentUpgradeableProxy; these describe its current implementation. Upgrades
    // go through the proxy's ProxyAdmin (owned by the upgrade timelock), not through the router.

    /// @notice The module serving `selector`, or `address(0)`.
    function moduleOf(bytes4 selector) external view returns (address);

    function KEEPER_MODULE() external view returns (address);

    function BUY_MODULE() external view returns (address);

    function USER_MODULE() external view returns (address);

    function VIEW_MODULE() external view returns (address);
}
