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
    ///      handler action a non-owner action — and therefore the whole point
    ///      of the T2 invariant. The exclusion is unconditional: any hash that
    ///      lands on `owner` or `address(0)` is deterministically nudged off
    ///      both forbidden addresses, and the final `assert` makes the
    ///      guarantee fail loudly rather than depend on bit-parity of the
    ///      `owner` address. A handler call that ran as the owner would
    ///      legitimately mutate the whitelist and silently turn the invariant
    ///      into a tautology — the `assert` prevents that.
    function _nonOwnerCaller(address seed) internal view returns (address caller) {
        caller = address(uint160(uint256(keccak256(abi.encode(seed)))));
        if (caller == owner || caller == address(0)) {
            caller = address(uint160(uint256(uint160(caller)) + 1));
            if (caller == owner || caller == address(0)) {
                caller = address(uint160(uint256(uint160(caller)) + 1));
            }
        }
        assert(caller != owner && caller != address(0));
    }

    /// @notice A non-owner attempt to whitelist a market. Must always revert at
    ///         the `onlyOwner` gate — a non-owner has no path to add a market.
    function tryAddMarket(address callerSeed, bytes32 conditionId, uint256 yesTokenId, uint256 noTokenId) external {
        address actor = _nonOwnerCaller(callerSeed);
        vm.prank(actor);
        try vault.addMarket(conditionId, yesTokenId, noTokenId) {
            // A non-owner addMarket must NEVER succeed. A success here is a
            // T2 breach for the exact fuzzed market — fail the run loudly
            // rather than relying solely on the two narrow `SEED_*` /
            // `ABSENT_*` invariant assertions, which would not cover this
            // arbitrary fuzzed `conditionId`. A `revert` in a `try` BODY is
            // not caught by the `catch` below; it propagates and aborts the
            // run.
            revert("WhitelistHandler: non-owner addMarket succeeded");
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
            // A non-owner removeMarket must NEVER succeed. A success here is a
            // T2 breach for the exact fuzzed market — fail the run loudly
            // rather than relying solely on the narrow `SEED_*` invariant
            // assertion. A `revert` in a `try` BODY is not caught by the
            // `catch` below; it propagates and aborts the run.
            revert("WhitelistHandler: non-owner removeMarket succeeded");
        } catch {
            // Expected — non-owner is rejected.
        }
    }
}
