// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Create2} from "@openzeppelin/contracts/utils/Create2.sol";
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";
import {IUniswapV3Pool} from "univ3-core/interfaces/IUniswapV3Pool.sol";
import {SwapAdapterV3Direct} from "./adapters/SwapAdapterV3Direct.sol";
import {IProtectedBuyRouterTypes} from "./interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool} from "./interfaces/IPanoptic.sol";
import {ISwapAdapter} from "./interfaces/ISwapAdapter.sol";
import {IWETH} from "./interfaces/IWETH.sol";
import {ProtectedBuyRouter} from "./ProtectedBuyRouter.sol";

/// @title ProtectedBuyFactory
/// @notice Deploys one Protected Buy Router per Panoptic market and keeps the list of markets.
/// @dev A router is four contracts of ~23 KB each (router, user, keeper and view modules). The factory cannot contain
///      their bytecode (EIP-170), and deploying all four in one transaction would pass the per-transaction gas cap
///      (EIP-7825). So a market is built in stages, one contract per transaction:
///        1. `createMarket` (owner): checks the market, deploys its swap adapter and fixes the configuration.
///        2. `deployNext` x4 (anyone): deploys the keeper, user and view modules, then the router. Each call brings
///           the contract's creation code; the factory accepts it only if its hash is the one approved at
///           construction, and appends the constructor arguments itself. So whoever sends the code, the result is
///           the reviewed code wired to this market.
///      The factory owner decides which markets exist and with which parameters; each router then belongs to the
///      owner named in its configuration (the timelock).
contract ProtectedBuyFactory {
    /// @notice The next contract a market needs, or LIVE once its router is deployed.
    enum Stage {
        NONE,
        KEEPER,
        USER,
        VIEW,
        ROUTER,
        LIVE
    }

    /// @notice Router configuration chosen when the market is created.
    struct Config {
        address owner; // router owner (timelock)
        address guardian; // may pause new entries without delay
        IProtectedBuyRouterTypes.Params params;
        uint96 maxBounty; // cap on keeper/liquidation bounties, in asset units
    }

    struct Market {
        IPanopticPool panopticPool;
        IERC20 asset;
        IERC20 quote;
        IUniswapV3Pool swapPool;
        ISwapAdapter adapter;
        address keeperModule;
        address userModule;
        address viewModule;
        address router;
        Stage stage;
    }

    /// @notice Everything a frontend needs to list a market.
    struct MarketInfo {
        bytes32 key;
        address router;
        address panopticPool;
        address swapPool;
        address asset;
        address quote;
        Stage stage;
    }

    error Unauthorized();
    error InvalidMarket();
    error MarketExists();
    error WrongStage();
    error UnapprovedCode();

    event OwnerUpdated(address owner);
    event MarketCreated(bytes32 indexed key, address indexed panopticPool, address indexed asset, address quote);
    event ConfigUpdated(bytes32 indexed key);
    event Deployed(bytes32 indexed key, Stage indexed stage, address deployed);
    event MarketLive(bytes32 indexed key, address indexed router);

    ISignatureTransfer public immutable PERMIT2;
    IWETH public immutable WETH;
    bytes32 public immutable KEEPER_CODE_HASH;
    bytes32 public immutable USER_CODE_HASH;
    bytes32 public immutable VIEW_CODE_HASH;
    bytes32 public immutable ROUTER_CODE_HASH;

    address public owner;
    mapping(bytes32 key => Market) internal _markets;
    mapping(bytes32 key => Config) internal _configs;
    bytes32[] public marketKeys;

    /// @param codeHashes keccak256 of the creation code of KeeperModule, UserModule, ViewModule, ProtectedBuyRouter.
    constructor(address owner_, ISignatureTransfer permit2, IWETH weth, bytes32[4] memory codeHashes) {
        owner = owner_;
        PERMIT2 = permit2;
        WETH = weth;
        (KEEPER_CODE_HASH, USER_CODE_HASH, VIEW_CODE_HASH, ROUTER_CODE_HASH) =
        (codeHashes[0], codeHashes[1], codeHashes[2], codeHashes[3]);
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert Unauthorized();
        _;
    }

    /// @notice One market per (Panoptic pool, asset).
    function marketKey(IPanopticPool panopticPool, IERC20 asset) public pure returns (bytes32) {
        return keccak256(abi.encode(panopticPool, asset));
    }

    // ------------------------------------------------------------------ market creation

    /// @notice Start a market: protected buys of `asset` on `panopticPool` (a Panoptic V2 market on Uniswap v3).
    function createMarket(IPanopticPool panopticPool, IERC20 asset, Config calldata config)
        external
        onlyOwner
        returns (bytes32 key)
    {
        key = marketKey(panopticPool, asset);
        Market storage m = _markets[key];
        if (m.stage != Stage.NONE) revert MarketExists();

        // the market's two tokens, its Uniswap v3 pool, and which side the asset is on
        address t0 = panopticPool.collateralToken0().asset();
        address t1 = panopticPool.collateralToken1().asset();
        if (address(asset) == address(0) || (address(asset) != t0 && address(asset) != t1)) revert InvalidMarket();
        bytes memory poolKey = panopticPool.poolKey();
        if (poolKey.length != 32) revert InvalidMarket(); // Uniswap v4 markets key their pool differently
        IUniswapV3Pool swapPool = abi.decode(poolKey, (IUniswapV3Pool));
        if (swapPool.token0() != t0 || swapPool.token1() != t1) revert InvalidMarket();

        m.panopticPool = panopticPool;
        m.asset = asset;
        m.quote = IERC20(address(asset) == t0 ? t1 : t0);
        m.swapPool = swapPool;
        m.adapter = new SwapAdapterV3Direct{salt: key}(swapPool);
        m.stage = Stage.KEEPER;
        _configs[key] = config;
        marketKeys.push(key);
        emit MarketCreated(key, address(panopticPool), address(asset), address(m.quote));
    }

    /// @notice Change a market's configuration before its router is deployed (for example after the router stage
    ///         reverted on invalid parameters).
    function setConfig(bytes32 key, Config calldata config) external onlyOwner {
        Stage s = _markets[key].stage;
        if (s == Stage.NONE || s == Stage.LIVE) revert WrongStage();
        _configs[key] = config;
        emit ConfigUpdated(key);
    }

    /// @notice Deploy the market's next contract from `creationCode`, which must hash to the approved code for that
    ///         stage. The factory appends the constructor arguments. Callable by anyone.
    function deployNext(bytes32 key, bytes calldata creationCode) external returns (address deployed) {
        Market storage m = _markets[key];
        Stage s = m.stage;
        if (s == Stage.NONE || s == Stage.LIVE) revert WrongStage();
        if (keccak256(creationCode) != _codeHash(s)) revert UnapprovedCode();

        deployed = Create2.deploy(0, key, bytes.concat(creationCode, _constructorArgs(m, _configs[key], s)));
        if (s == Stage.KEEPER) m.keeperModule = deployed;
        else if (s == Stage.USER) m.userModule = deployed;
        else if (s == Stage.VIEW) m.viewModule = deployed;
        else m.router = deployed;
        m.stage = Stage(uint8(s) + 1);
        emit Deployed(key, s, deployed);
        if (m.stage == Stage.LIVE) emit MarketLive(key, deployed);
    }

    function _codeHash(Stage s) internal view returns (bytes32) {
        if (s == Stage.KEEPER) return KEEPER_CODE_HASH;
        if (s == Stage.USER) return USER_CODE_HASH;
        if (s == Stage.VIEW) return VIEW_CODE_HASH;
        return ROUTER_CODE_HASH;
    }

    function _constructorArgs(Market storage m, Config storage c, Stage s) internal view returns (bytes memory) {
        if (s == Stage.KEEPER) return abi.encode(m.panopticPool, m.asset, PERMIT2, WETH);
        if (s == Stage.USER || s == Stage.VIEW) {
            return abi.encode(m.panopticPool, m.asset, PERMIT2, WETH, m.keeperModule);
        }
        return abi.encode(
            ProtectedBuyRouter.Init({
                panopticPool: m.panopticPool,
                asset: m.asset,
                adapter: m.adapter,
                permit2: PERMIT2,
                weth: WETH,
                owner: c.owner,
                guardian: c.guardian,
                params: c.params,
                maxBounty: c.maxBounty,
                userModule: m.userModule,
                keeperModule: m.keeperModule,
                viewModule: m.viewModule
            })
        );
    }

    // ------------------------------------------------------------------ admin

    function setOwner(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert Unauthorized();
        owner = newOwner;
        emit OwnerUpdated(newOwner);
    }

    // ------------------------------------------------------------------ views

    function marketCount() external view returns (uint256) {
        return marketKeys.length;
    }

    function getMarket(bytes32 key) external view returns (Market memory) {
        return _markets[key];
    }

    function getConfig(bytes32 key) external view returns (Config memory) {
        return _configs[key];
    }

    /// @notice Every market, in creation order, including ones still being deployed (check `stage`).
    function getMarkets() external view returns (MarketInfo[] memory list) {
        uint256 n = marketKeys.length;
        list = new MarketInfo[](n);
        for (uint256 i; i < n; i++) {
            bytes32 key = marketKeys[i];
            Market storage m = _markets[key];
            list[i] = MarketInfo({
                key: key,
                router: m.router,
                panopticPool: address(m.panopticPool),
                swapPool: address(m.swapPool),
                asset: address(m.asset),
                quote: address(m.quote),
                stage: m.stage
            });
        }
    }
}
