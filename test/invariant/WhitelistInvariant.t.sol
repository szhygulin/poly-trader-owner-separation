// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { StdInvariant } from "forge-std/StdInvariant.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";
import { WhitelistHandler } from "./handlers/WhitelistHandler.sol";

/// @title WhitelistInvariant
/// @notice Whitelist invariant suite for `PolymarketVault`. The fuzzer drives
///         only the bounded `WhitelistHandler` actor surface, whose every action
///         is a non-owner attempt to mutate the whitelist. The suite proves that
///         no non-owner call sequence ever mutates the whitelist set (threat
///         T2): the owner seeds one known market before the fuzz run, and the
///         invariants assert that market stays whitelisted and a never-added
///         market stays absent across every fuzzed sequence.
/// @dev    This suite COMPLEMENTS `test_NoTradingKeyEntrypoint` in
///         `VaultAccessControl.t.sol`. The unit test proves no *direct*
///         trading-key whitelist mutator exists (a single pranked call reverts);
///         this invariant proves no *sequence* of non-owner calls — across
///         `runs = 256` × `depth = 64` randomized sequences — ever reaches a
///         mutated whitelist. Together: the trading key cannot add or remove a
///         market by any means, direct or sequential.
///
///         The handler exposes ONLY non-owner attempts; an owner-driven mutator
///         is deliberately absent so the protected state (seeded market stays
///         whitelisted, absent market stays absent) is only ever challenged by
///         non-owner sequences.
contract WhitelistInvariant is StdInvariant, Test {
    PolymarketVault internal vault;
    WhitelistHandler internal handler;

    address internal owner = makeAddr("owner");
    address internal tradingKey = makeAddr("tradingKey");

    /// @notice A market the owner whitelists in `setUp` — it must STAY
    ///         whitelisted; no non-owner sequence may remove it.
    bytes32 internal constant SEED_CONDITION = bytes32(uint256(0x5EED));
    uint256 internal constant SEED_YES = 0x5EED_01;
    uint256 internal constant SEED_NO = 0x5EED_02;

    /// @notice A market the owner NEVER whitelists — it must STAY absent; no
    ///         non-owner sequence may add it.
    bytes32 internal constant ABSENT_CONDITION = bytes32(uint256(0xAB5E47));
    uint256 internal constant ABSENT_YES = 0xAB5E47_01;

    function setUp() public {
        vault = new PolymarketVault(owner, tradingKey);

        // Owner seeds one known-good market BEFORE the handler is registered so
        // the invariant has a concrete state to protect: a market that must
        // stay whitelisted. `ABSENT_CONDITION` / `ABSENT_YES` are never added —
        // they are the known-absent state that must stay absent.
        vm.prank(owner);
        vault.addMarket(SEED_CONDITION, SEED_YES, SEED_NO);

        handler = new WhitelistHandler(vault, owner);

        // Register ONLY the handler — the fuzzer drives the vault exclusively
        // through the bounded non-owner handler surface, never directly.
        targetContract(address(handler));
    }

    /// @notice The owner-seeded market stays whitelisted across every fuzzed
    ///         sequence of non-owner calls — its `conditionId` and both outcome
    ///         token ids still resolve as whitelisted. A failure would mean a
    ///         non-owner sequence de-whitelisted a market only the owner may
    ///         remove.
    function invariant_SeededMarketStaysWhitelisted() public view {
        assertTrue(
            vault.isConditionWhitelisted(SEED_CONDITION),
            "a non-owner action sequence removed the seeded market's conditionId"
        );
        assertTrue(
            vault.isTokenWhitelisted(SEED_YES), "a non-owner action sequence removed the seeded market's YES token"
        );
        assertTrue(
            vault.isTokenWhitelisted(SEED_NO), "a non-owner action sequence removed the seeded market's NO token"
        );
    }

    /// @notice A market the owner never added stays absent across every fuzzed
    ///         sequence of non-owner calls — its `conditionId` and YES token id
    ///         still resolve as NOT whitelisted. A failure would mean a
    ///         non-owner sequence whitelisted a market only the owner may add.
    function invariant_AbsentMarketStaysAbsent() public view {
        assertFalse(
            vault.isConditionWhitelisted(ABSENT_CONDITION),
            "a non-owner action sequence whitelisted a never-added conditionId"
        );
        assertFalse(
            vault.isTokenWhitelisted(ABSENT_YES), "a non-owner action sequence whitelisted a never-added token id"
        );
    }
}
