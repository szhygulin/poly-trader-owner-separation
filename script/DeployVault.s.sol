// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Script } from "forge-std/Script.sol";
import { console2 } from "forge-std/console2.sol";
import { PolymarketVault } from "../src/PolymarketVault.sol";

/// @title DeployVault
/// @notice Foundry deploy script that constructs a `PolymarketVault`.
/// @dev    Reads the owner (withdrawal key) and trading key from environment
///         variables, defaulting to `msg.sender` and `address(0)` respectively
///         so a dry `forge script` run succeeds with no configuration. This is
///         the deployability proof for Phase 1 — it does not target a fork.
contract DeployVault is Script {
    /// @notice Deploys a `PolymarketVault` and logs its address.
    /// @return vault The deployed vault instance.
    function run() external returns (PolymarketVault vault) {
        address owner = vm.envOr("VAULT_OWNER", msg.sender);
        address tradingKey = vm.envOr("VAULT_TRADING_KEY", address(0));

        vm.startBroadcast();
        vault = new PolymarketVault(owner, tradingKey);
        vm.stopBroadcast();

        console2.log("PolymarketVault deployed at:", address(vault));
        console2.log("  owner      :", owner);
        console2.log("  tradingKey :", tradingKey);
    }
}
