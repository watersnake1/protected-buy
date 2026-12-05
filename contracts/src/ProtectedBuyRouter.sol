// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ISignatureTransfer} from "permit2/interfaces/ISignatureTransfer.sol";
import {IRouterModule} from "./interfaces/IProtectedBuyRouter.sol";
import {IPanopticPool} from "./interfaces/IPanoptic.sol";
import {ISwapAdapter} from "./interfaces/ISwapAdapter.sol";
import {IWETH} from "./interfaces/IWETH.sol";
import {RouterBase} from "./router/RouterBase.sol";

/// @title ProtectedBuyRouter
/// @notice Buy spot ETH with USDC and get a Panoptic V2 long put covering it, in one transaction. All puts live in one
///         Panoptic account owned by this contract; per-user records are kept here and represented by ERC-6909
///         receipts.
/// @dev The full external interface is `IProtectedBuyRouter`. This contract is the part that never changes: storage,
///      admin, ERC-6909 receipts and routing. Everything else (entries, position management, upkeep, views) lives in
///      modules, called by delegatecall on this contract's storage. The upgrader (a timelock with a longer delay
///      than the owner's) can replace the modules with `setModules`; the router's address, and so its Panoptic
///      account, positions and collateral, stay put. Setting the upgrader to `address(0)` freezes the modules.
contract ProtectedBuyRouter is RouterBase {
    using SafeERC20 for IERC20;

    struct Init {
        IPanopticPool panopticPool;
        ISwapAdapter adapter;
        ISignatureTransfer permit2;
        IWETH weth;
        address owner; // parameter changes (TimelockController)
        address guardian; // may pause new entries without delay
        address upgrader; // module replacement (TimelockController with a longer delay)
        Params params;
        address keeperModule;
        address[] modules; // the other modules: buy, user, view
    }

    constructor(Init memory i) RouterBase(i.panopticPool, i.permit2, i.weth) {
        owner = i.owner;
        guardian = i.guardian;
        _upgrader = i.upgrader;
        swapAdapter = i.adapter;
        _validateParams(i.params);
        _params = i.params;
        _buckets.push();
        _setModules(i.keeperModule, i.modules);

        USDC.forceApprove(address(CT_USDC), type(uint256).max);
        IERC20(address(WETH)).forceApprove(address(CT_WETH), type(uint256).max);
    }

    receive() external payable {
        if (msg.sender != address(WETH)) revert Unauthorized();
    }

    /// @notice Forward every function the router does not serve itself to the module registered for it.
    fallback() external payable {
        address module = _moduleOf[msg.sig];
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

    modifier onlyOwner() {
        if (msg.sender != owner) revert Unauthorized();
        _;
    }

    /// @dev Fails closed once the upgrader is `address(0)` (frozen).
    modifier onlyUpgrader() {
        if (msg.sender != _upgrader || msg.sender == address(0)) revert Unauthorized();
        _;
    }

    // ------------------------------------------------------------------ admin

    function setParams(Params calldata p) external onlyOwner {
        _validateParams(p);
        if ((p.gridSpacing != _params.gridSpacing || p.width != _params.width) && liveBucketCount != 0) {
            revert InvalidParams();
        }
        _params = p;
        emit ParamsUpdated(p);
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

    // ------------------------------------------------------------------ upgrades

    /// @notice Replace the modules, then optionally run `migration` once, by delegatecall, to bring existing state in
    ///         line with the new code. Holds the reentrancy lock throughout, so a migration may use the internal
    ///         reconcile hook but no module function can re-enter.
    function setModules(
        address keeperModule_,
        address[] calldata modules,
        address migration,
        bytes calldata migrationData
    ) external onlyUpgrader nonReentrant {
        _setModules(keeperModule_, modules);
        if (migration != address(0)) {
            (bool ok, bytes memory ret) = migration.delegatecall(migrationData);
            if (!ok) {
                assembly ("memory-safe") {
                    revert(add(ret, 0x20), mload(ret))
                }
            }
        }
        emit ModulesUpdated(keeperModule_, modules, migration);
    }

    /// @notice Hand the upgrade role on. `address(0)` freezes the modules for good.
    function setUpgrader(address newUpgrader) external onlyUpgrader {
        _upgrader = newUpgrader;
        emit UpgraderUpdated(newUpgrader);
    }

    function upgrader() external view returns (address) {
        return _upgrader;
    }

    function keeperModule() external view returns (address) {
        return _keeperModule;
    }

    function moduleOf(bytes4 selector) external view returns (address) {
        return _moduleOf[selector];
    }

    function routes() external view returns (bytes4[] memory selectors, address[] memory modules) {
        selectors = _routedSelectors;
        modules = new address[](selectors.length);
        for (uint256 i; i < selectors.length; i++) {
            modules[i] = _moduleOf[selectors[i]];
        }
    }

    /// @dev Clear the routing table and rebuild it from the modules' own selector lists.
    function _setModules(address keeper, address[] memory modules) internal {
        uint256 n = _routedSelectors.length;
        for (uint256 i; i < n; i++) {
            delete _moduleOf[_routedSelectors[i]];
        }
        delete _routedSelectors;

        _route(keeper);
        for (uint256 i; i < modules.length; i++) {
            _route(modules[i]);
        }
        _keeperModule = keeper;
    }

    /// @dev A module must be built for this market (same Panoptic pool, WETH and Permit2: the immutables it was
    ///      compiled with are the ones it will use on this router's storage), and may not claim a routed selector.
    function _route(address module) internal {
        if (
            module.code.length == 0 || IRouterModule(module).PANOPTIC_POOL() != address(PANOPTIC_POOL)
                || IRouterModule(module).WETH() != address(WETH) || IRouterModule(module).PERMIT2() != address(PERMIT2)
        ) revert InvalidModule(module);
        bytes4[] memory selectors = IRouterModule(module).routedSelectors();
        for (uint256 i; i < selectors.length; i++) {
            bytes4 s = selectors[i];
            if (_moduleOf[s] != address(0)) revert SelectorClash(s);
            _moduleOf[s] = module;
            _routedSelectors.push(s);
        }
    }
}
