// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { PolymarketVault } from "../../../src/PolymarketVault.sol";

/// @title WhitelistHandler
/// @notice Bounded actor surface for the `PolymarketVault` whitelist invariant
///         fuzzer. The handler is the ONLY contract registered via
///         `targetContract` — the fuzzer drives the vault exclusively through
///         these `try*` functions, never directly.
/// @dev    Every action here is a NON-owner action: `tryAddMarket` and
///         `tryRemoveMarket` prank a `_nonOwnerCaller` derived from a fuzzed
///         seed, so each `addMarket` / `removeMarket` call reverts at the
///         vault's `onlyOwner` gate. The handler deliberately exposes NO
///         owner-driven action — an owner-driven mutator would change the
///         whitelist set legitimately and would not test the threat. The single
///         property the invariant suite asserts is that no non-owner call
///         sequence ever mutates the whitelist set (threat T2).
///
///         Each vault call is wrapped in `try/catch` so the expected revert
///         does not abort the fuzz run (`fail_on_revert = false` is set in
///         `foundry.toml`, but the explicit guard keeps the intent clear) —
///         mirrors `VaultHandler`'s pattern.
contract WhitelistHandler is Test {
    PolymarketVault internal immutable vault;

    /// @notice The vault owner. Fuzzed callers are forced to differ from this
    ///         address so the handler only ever exercises non-owner actions.
    address internal immutable owner;

    constructor(PolymarketVault vault_, address owner_) {
        vault = vault_;
        owner = owner_;
    }

    /// @dev Maps a fuzzed seed to a deterministic non-owner, non-zero caller.
    ///      Forcing the caller off the owner address is what makes every
    ///      handler action a non-owner action. Copied from `VaultHandler`.
    function _nonOwnerCaller(address seed) internal view returns (address caller) {
        caller = address(uint160(uint256(keccak256(abi.encode(seed))) | 1));
        if (caller == owner) {
            caller = address(uint160(uint256(uint160(caller)) ^ 1));
        }
    }

    /// @notice A non-owner attempt to whitelist a market. Must always revert at
    ///         the `onlyOwner` gate — a non-owner has no path to add a market.
    function tryAddMarket(address callerSeed, bytes32 conditionId, uint256 yesTokenId, uint256 noTokenId) external {
        address actor = _nonOwnerCaller(callerSeed);
        vm.prank(actor);
        try vault.addMarket(conditionId, yesTokenId, noTokenId) {
            // A non-owner addMarket must never succeed; if it does the
            // invariant assertions in the test will catch the set mutation.
        } catch {
            // Expected — non-owner is rejected with OwnableUnauthorizedAccount.
        }
    }

    /// @notice A non-owner attempt to remove a market from the whitelist. Must
    ///         always revert at the `onlyOwner` gate — a non-owner has no path
    ///         to de-whitelist a market.
    function tryRemoveMarket(address callerSeed, bytes32 conditionId) external {
        address actor = _nonOwnerCaller(callerSeed);
        vm.prank(actor);
        try vault.removeMarket(conditionId) {
            // A non-owner removeMarket must never succeed.
        } catch {
            // Expected — non-owner is rejected.
        }
    }
}
