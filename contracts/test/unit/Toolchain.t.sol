// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

// Uniswap v4 + Permit2
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "v4-core/interfaces/callback/IUnlockCallback.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {PoolId} from "v4-core/types/PoolId.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {IPermit2} from "permit2/interfaces/IPermit2.sol";

// Panoptic V2
import {PanopticPoolV2} from "panoptic/PanopticPool.sol";
import {CollateralTrackerV2} from "panoptic/CollateralTracker.sol";
import {TokenId} from "panoptic/types/TokenId.sol";

// OpenZeppelin
import {ERC6909} from "@openzeppelin/contracts/token/ERC6909/ERC6909.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

import {MainnetAddresses as M} from "src/libraries/MainnetAddresses.sol";

/// @notice Checks that every dependency resolves and compiles together under the project's solc settings.
contract ToolchainTest is Test {
    function test_dependenciesCompile() public pure {
        PoolKey memory key = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(M.USDC),
            fee: M.ETH_USDC_FEE,
            tickSpacing: M.ETH_USDC_TICK_SPACING,
            hooks: IHooks(address(0))
        });
        assertTrue(PoolId.unwrap(key.toId()) != bytes32(0));

        assertGt(type(PanopticPoolV2).creationCode.length, 0);
        assertGt(type(CollateralTrackerV2).creationCode.length, 0);
        assertEq(TokenId.unwrap(TokenId.wrap(42)), 42);

        assertEq(type(IUnlockCallback).interfaceId, IUnlockCallback.unlockCallback.selector);
        assertTrue(IPoolManager.unlock.selector != bytes4(0));
        assertEq(type(IPermit2).name, "IPermit2");
        assertEq(type(ERC6909).name, "ERC6909");
        assertEq(type(ReentrancyGuardTransient).name, "ReentrancyGuardTransient");
    }
}
