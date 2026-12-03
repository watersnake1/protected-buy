// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {StateLibrary} from "v4-core/libraries/StateLibrary.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {Currency} from "v4-core/types/Currency.sol";

import {MainnetAddresses as M} from "src/libraries/MainnetAddresses.sol";

/// @notice Base for mainnet-fork tests. Skips cleanly when MAINNET_RPC_URL is not set.
/// @dev Set FORK_BLOCK to pin a block (recommended for reproducible M0 measurements).
abstract contract MainnetForkTest is Test {
    bool internal forked;

    function setUp() public virtual {
        string memory rpc = vm.envOr("MAINNET_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        uint256 blockNumber = vm.envOr("FORK_BLOCK", uint256(0));
        if (blockNumber == 0) vm.createSelectFork(rpc);
        else vm.createSelectFork(rpc, blockNumber);
        forked = true;
    }

    function ethUsdcKey() internal pure returns (PoolKey memory) {
        return PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(M.USDC),
            fee: M.ETH_USDC_FEE,
            tickSpacing: M.ETH_USDC_TICK_SPACING,
            hooks: IHooks(address(0))
        });
    }
}

/// @notice M0 sanity checks: the addresses in MainnetAddresses are live and the ETH/USDC 5 bps v4 pool exists.
contract MainnetStateForkTest is MainnetForkTest {
    using StateLibrary for IPoolManager;

    function test_fork_dependenciesHaveCode() public view {
        assertGt(M.POOL_MANAGER.code.length, 0, "PoolManager");
        assertGt(M.PERMIT2.code.length, 0, "Permit2");
        assertGt(M.USDC.code.length, 0, "USDC");
        assertGt(M.PANOPTIC_FACTORY_V4.code.length, 0, "PanopticFactoryV4");
        assertGt(M.PANOPTIC_SFPM_V4.code.length, 0, "SFPM V4");
        assertGt(M.PANOPTIC_RISK_ENGINE.code.length, 0, "RiskEngine");
    }

    function test_fork_ethUsdcPoolInitialized() public {
        (uint160 sqrtPriceX96, int24 tick,,) = IPoolManager(M.POOL_MANAGER).getSlot0(ethUsdcKey().toId());
        assertGt(sqrtPriceX96, 0, "pool not initialized");
        assertGt(IPoolManager(M.POOL_MANAGER).getLiquidity(ethUsdcKey().toId()), 0, "no liquidity");
        emit log_named_int("ETH/USDC 5bps tick", tick);
    }
}
