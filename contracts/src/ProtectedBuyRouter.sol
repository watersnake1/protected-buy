// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {IProtectedBuyRouter, IRouterModule} from "./interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool} from "./interfaces/IPanoptic.sol";
import {ISwapAdapter} from "./interfaces/ISwapAdapter.sol";
import {IWETH} from "./interfaces/IWETH.sol";
import {RouterBase} from "./router/RouterBase.sol";

/// @title ProtectedBuyRouter
/// @notice Buy a spot asset with the market's quote token and get a Panoptic V2 long put covering it, in one
///         transaction. All puts live in one Panoptic account owned by this contract; per-user records are kept here
///         and represented by ERC-6909 receipts. One router per Panoptic market (see ProtectedBuyFactory).
/// @dev The implementation behind an OpenZeppelin TransparentUpgradeableProxy (the proxy's address is "the router":
///      it owns the Panoptic account, positions and collateral). The full external interface is
///      `IProtectedBuyRouter`. This contract serves admin and receipts itself and forwards the rest to four modules
///      by delegatecall (the code does not fit in one contract under EIP-170). The modules are fixed per
///      implementation: an upgrade deploys new modules and a new implementation, then the ProxyAdmin's owner (a
///      timelock with a longer delay than the owner's) points the proxy at it. There is no upgrade logic here.
contract ProtectedBuyRouter is RouterBase, Initializable {
    using SafeERC20 for IERC20;

    /// @notice The modules of one implementation, all built for the same market.
    struct Modules {
        address keeper; // upkeep, and the internal reconcile hook
        address buy;
        address user;
        address view_;
    }

    address public immutable BUY_MODULE;
    address public immutable USER_MODULE;
    address public immutable VIEW_MODULE;
    /// @notice Cap on the keeper and liquidation bounties, in asset units (set per market: 1 unit of WBTC and of WETH
    ///         are worth very different amounts). Carried over by every release for the market.
    uint96 public immutable MAX_BOUNTY;

    /// @dev Checks that every module was built for this market and this keeper, and that each function a module
    ///      claims (`routedSelectors`) is routed to it, then locks the implementation itself: only the proxy is
    ///      initialized.
    constructor(
        IPanopticPool panopticPool,
        IERC20 asset,
        ISignatureTransfer permit2,
        IWETH weth,
        uint96 maxBounty,
        Modules memory m
    ) RouterBase(panopticPool, asset, permit2, weth, m.keeper) {
        MAX_BOUNTY = maxBounty;
        BUY_MODULE = m.buy;
        USER_MODULE = m.user;
        VIEW_MODULE = m.view_;
        address[4] memory modules = [m.keeper, m.buy, m.user, m.view_];
        for (uint256 i; i < 4; i++) {
            _checkModule(modules[i]);
        }
        _disableInitializers();
    }

    /// @notice Set up the proxy's state; called once, by the proxy's constructor.
    function initialize(address owner_, address guardian_, ISwapAdapter adapter, Params calldata p)
        external
        initializer
    {
        if (owner_ == address(0) || address(adapter) == address(0)) revert InvalidParams();
        owner = owner_;
        guardian = guardian_;
        swapAdapter = adapter;
        _checkParams(p);
        _params = p;
        _buckets.push();
        nextPositionId = 1;

        QUOTE.forceApprove(address(CT_QUOTE), type(uint256).max);
        ASSET.forceApprove(address(CT_ASSET), type(uint256).max);
    }

    receive() external payable {
        if (msg.sender != address(WETH)) revert Unauthorized();
    }

    /// @notice Forward every function this contract does not serve itself to the module that implements it.
    fallback() external payable {
        if (address(this) == SELF) revert NotDelegated(); // the implementation is only used through the proxy
        address module = moduleOf(msg.sig);
        if (module == address(0)) revert UnknownFunction();
        assembly ("memory-safe") {
            calldatacopy(0, 0, calldatasize())
            let ok := delegatecall(gas(), module, 0, calldatasize(), 0, 0)
            returndatacopy(0, 0, returndatasize())
            switch ok
            case 0 { revert(0, returndatasize()) }
            default { return(0, returndatasize()) }
        }
    }

    /// @notice The module serving `selector`, or `address(0)`. Fixed for this implementation.
    function moduleOf(bytes4 s) public view returns (address) {
        if (s == IProtectedBuyRouter.protectedBuy.selector) return BUY_MODULE;
        if (
            s == IProtectedBuyRouter.unwind.selector || s == IProtectedBuyRouter.claim.selector
                || s == IProtectedBuyRouter.topUp.selector || s == IProtectedBuyRouter.setRehedgeMode.selector
                || s == IProtectedBuyRouter.liquidateUser.selector
        ) return USER_MODULE;
        if (
            s == IProtectedBuyRouter.reconcile.selector || s == IProtectedBuyRouter.rehedge.selector
                || s == IProtectedBuyRouter.consolidate.selector || s == IProtectedBuyRouter.checkpoint.selector
                || s == IProtectedBuyRouter.pokeOracle.selector
        ) return KEEPER_MODULE;
        if (
            s == IProtectedBuyRouter.getPosition.selector || s == IProtectedBuyRouter.getBucket.selector
                || s == IProtectedBuyRouter.positionList.selector || s == IProtectedBuyRouter.params.selector
                || s == IProtectedBuyRouter.bucketCount.selector || s == IProtectedBuyRouter.accountHealthBps.selector
                || s == IProtectedBuyRouter.positionEquityAsset.selector
                || s == IProtectedBuyRouter.positionClaimShares.selector
        ) return VIEW_MODULE;
        return address(0);
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert Unauthorized();
        _;
    }

    // ------------------------------------------------------------------ admin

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

    // ------------------------------------------------------------------ construction checks

    /// @dev A module must have code, be built for this market and asset (the immutables it was compiled with are the
    ///      ones it will use on the proxy's storage) and this keeper, and every function it claims must be routed to
    ///      it.
    function _checkModule(address module) private view {
        if (
            module.code.length == 0 || IRouterModule(module).PANOPTIC_POOL() != address(PANOPTIC_POOL)
                || IRouterModule(module).ASSET() != address(ASSET) || IRouterModule(module).WETH() != address(WETH)
                || IRouterModule(module).PERMIT2() != address(PERMIT2)
                || IRouterModule(module).KEEPER_MODULE() != KEEPER_MODULE
        ) revert InvalidModule(module);
        bytes4[] memory selectors = IRouterModule(module).routedSelectors();
        for (uint256 i; i < selectors.length; i++) {
            if (moduleOf(selectors[i]) != module) revert InvalidModule(module);
        }
    }
}
