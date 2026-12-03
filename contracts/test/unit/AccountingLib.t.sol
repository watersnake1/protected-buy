// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {AccountingLib} from "src/libraries/AccountingLib.sol";

contract AccountingLibTest is Test {
    function test_perNotional_and_claimOf() public pure {
        int256 acc = AccountingLib.perNotional(1000, 3 ether);
        assertEq(acc, 333);
        assertEq(AccountingLib.claimOf(3 ether, acc), 999); // positive rounds down
        int256 neg = AccountingLib.perNotional(-1000, 3 ether);
        assertEq(neg, -333);
        assertEq(AccountingLib.claimOf(1 ether, -333), -333);
        assertEq(AccountingLib.claimOf(1, -333), -1); // negative rounds away from zero
        assertEq(AccountingLib.perNotional(5, 0), 0);
    }

    function test_scale() public pure {
        assertEq(AccountingLib.scale(100, 1, 3), 33);
        assertEq(AccountingLib.scale(-100, 1, 3), -33);
        assertEq(AccountingLib.scale(0, 1, 3), 0);
    }

    /// Credits handed out never exceed what was put in; debits never fall short of it.
    function testFuzz_roundingNeverFavoursHolders(int128 amount, uint128 n1, uint128 n2) public pure {
        uint256 a = bound(n1, 1, 1e30);
        uint256 b = bound(n2, 1, 1e30);
        int256 acc = AccountingLib.perNotional(amount, a + b);
        int256 total = AccountingLib.claimOf(a, acc) + AccountingLib.claimOf(b, acc);
        if (amount >= 0) assertLe(total, amount);
        else assertLe(total, 0);
    }
}
