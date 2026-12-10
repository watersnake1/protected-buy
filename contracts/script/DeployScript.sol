// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";

/// @notice Shared helpers for scripts that record deployments.
abstract contract DeployScript is Script {
    /// @notice True when this run sends real transactions to a public chain (not a simulation, not anvil).
    function _isRealBroadcast() internal view returns (bool) {
        return (vm.isContext(VmSafe.ForgeContext.ScriptBroadcast) || vm.isContext(VmSafe.ForgeContext.ScriptResume))
            && block.chainid != 31_337;
    }

    /// @notice Where to record addresses: the `envKey` variable if set; otherwise `deployments/<name>.json` for a real
    ///         broadcast and `deployments/<name>.fork.json` (git-ignored) for simulations and anvil, so a dry run never
    ///         overwrites a real record.
    function _recordFile(string memory envKey, string memory name) internal view returns (string memory) {
        string memory set = vm.envOr(envKey, string(""));
        if (bytes(set).length > 0) return set;
        return string.concat("deployments/", name, _isRealBroadcast() ? ".json" : ".fork.json");
    }

    function _chainName() internal view returns (string memory) {
        if (block.chainid == 1) return "mainnet";
        if (block.chainid == 11_155_111) return "sepolia";
        if (block.chainid == 8453) return "base";
        return vm.toString(block.chainid);
    }
}
