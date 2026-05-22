// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { Vm } from "forge-std/Vm.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";

/// @title VaultWhitelistTest
/// @notice Unit tests for the `PolymarketVault` owner-governed market whitelist
///         (WHTL-01 / WHTL-02 / WHTL-03 at the unit level). Proves offline:
///         - WHTL-01: the owner can `addMarket` a conditionId + its two outcome
///           token IDs; the market is then queryable by conditionId AND by both
///           token IDs. The five add-time rejections each revert with a precise
///           custom error. A non-owner caller (trading key or attacker) cannot
///           add a market — the threat-T2 structural block.
///         - WHTL-02: the owner can `removeMarket`; afterward no handle (the
///           conditionId or either token id) resolves as whitelisted. The
///           remove-time non-whitelisted rejection reverts. A previously removed
///           market can be re-added (removal fully clears storage).
///         - WHTL-03: the query helpers return `false`/zero for any conditionId
///           or tokenId the owner never added; the query surface cannot be
///           influenced by the trading key.
///
/// @dev    PITFALL-1 GUARD — `test_RemoveMarket_ClearsAllHandles` is the
///         load-bearing assertion that `removeMarket` clears the orphan-prone
///         reverse index: it re-queries BOTH outcome token IDs after removal and
///         asserts they no longer resolve as whitelisted. A removal that only
///         deletes the `markets` record (leaving `tokenToCondition` orphaned)
///         fails this test. See 02-RESEARCH.md § Pitfall 1.
contract VaultWhitelistTest is Test {
    PolymarketVault internal vault;

    address internal owner = makeAddr("owner");
    address internal tradingKey = makeAddr("tradingKey");
    address internal attacker = makeAddr("attacker");

    // Two distinct markets A and B — all ids non-zero and pairwise distinct.
    bytes32 internal constant CONDITION_A = bytes32(uint256(0xA11CE));
    uint256 internal constant YES_A = 1001;
    uint256 internal constant NO_A = 1002;

    bytes32 internal constant CONDITION_B = bytes32(uint256(0xB0B));
    uint256 internal constant YES_B = 2001;
    uint256 internal constant NO_B = 2002;

    function setUp() public {
        vault = new PolymarketVault(owner, tradingKey);
    }

    // --- WHTL-01: addMarket ---

    /// @notice WHTL-01 — the owner adds market A; it is then queryable as
    ///         whitelisted by its conditionId AND by both outcome token IDs, and
    ///         `marketOf` resolves either token id back to `CONDITION_A`.
    function test_AddMarket_OwnerSucceeds() public {
        vm.prank(owner);
        vault.addMarket(CONDITION_A, YES_A, NO_A);

        assertTrue(vault.isConditionWhitelisted(CONDITION_A), "conditionId not whitelisted after addMarket");
        assertTrue(vault.isTokenWhitelisted(YES_A), "YES token not whitelisted after addMarket");
        assertTrue(vault.isTokenWhitelisted(NO_A), "NO token not whitelisted after addMarket");
        assertEq(vault.marketOf(YES_A), CONDITION_A, "marketOf(YES) did not resolve to CONDITION_A");
        assertEq(vault.marketOf(NO_A), CONDITION_A, "marketOf(NO) did not resolve to CONDITION_A");
    }

    /// @notice WHTL-01 — `addMarket` emits `MarketWhitelisted(conditionId,
    ///         yesTokenId, noTokenId)` with the correct arguments.
    function test_AddMarket_EmitsEvent() public {
        vm.expectEmit(true, false, false, true, address(vault));
        emit PolymarketVault.MarketWhitelisted(CONDITION_A, YES_A, NO_A);
        vm.prank(owner);
        vault.addMarket(CONDITION_A, YES_A, NO_A);
    }

    /// @notice WHTL-01 — `addMarket` rejects a zero conditionId so the zero key
    ///         can never be populated (Pitfall 5).
    function test_AddMarket_ZeroConditionReverts() public {
        vm.prank(owner);
        vm.expectRevert(PolymarketVault.ZeroConditionId.selector);
        vault.addMarket(bytes32(0), YES_A, NO_A);
    }

    /// @notice WHTL-01 — `addMarket` rejects a zero outcome token id, checked
    ///         independently for the YES slot and the NO slot.
    function test_AddMarket_ZeroTokenReverts() public {
        vm.prank(owner);
        vm.expectRevert(PolymarketVault.ZeroTokenId.selector);
        vault.addMarket(CONDITION_A, 0, NO_A);

        vm.prank(owner);
        vm.expectRevert(PolymarketVault.ZeroTokenId.selector);
        vault.addMarket(CONDITION_A, YES_A, 0);
    }

    /// @notice WHTL-01 — `addMarket` rejects identical YES/NO token ids; a
    ///         binary market must carry two distinct outcomes (Pitfall 3).
    function test_AddMarket_DuplicateTokenReverts() public {
        vm.prank(owner);
        vm.expectRevert(PolymarketVault.DuplicateTokenId.selector);
        vault.addMarket(CONDITION_A, YES_A, YES_A);
    }

    /// @notice WHTL-01 — `addMarket` rejects a conditionId that is already
    ///         whitelisted (no silent overwrite of an active market).
    function test_AddMarket_DuplicateMarketReverts() public {
        vm.prank(owner);
        vault.addMarket(CONDITION_A, YES_A, NO_A);

        vm.prank(owner);
        vm.expectRevert(PolymarketVault.MarketAlreadyWhitelisted.selector);
        vault.addMarket(CONDITION_A, YES_A, NO_A);
    }

    /// @notice WHTL-01 — `addMarket` rejects a market that reuses a token id
    ///         already mapped to another condition; without this check the
    ///         reverse index would silently overwrite, corrupting the first
    ///         market's lookup (Pitfall 2).
    function test_AddMarket_TokenCollisionReverts() public {
        vm.prank(owner);
        vault.addMarket(CONDITION_A, YES_A, NO_A);

        // Market B reuses A's YES token id as its own YES token id.
        vm.prank(owner);
        vm.expectRevert(PolymarketVault.TokenAlreadyMapped.selector);
        vault.addMarket(CONDITION_B, YES_A, NO_B);
    }

    /// @notice WHTL-01 — a non-owner caller cannot add a market. The trading key
    ///         AND a generic attacker both revert `OwnableUnauthorizedAccount`.
    ///         This is the threat-T2 structural block at the unit level.
    function test_AddMarket_NonOwnerReverts() public {
        vm.prank(tradingKey);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, tradingKey));
        vault.addMarket(CONDITION_A, YES_A, NO_A);

        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.addMarket(CONDITION_A, YES_A, NO_A);
    }

    // --- WHTL-02: removeMarket ---

    /// @notice WHTL-02 — after `removeMarket` ALL THREE handles resolve
    ///         false/zero: the conditionId AND both outcome token IDs. This is
    ///         the Pitfall-1 orphaned-reverse-index guard — a removal that only
    ///         deletes the `markets` record fails this test.
    function test_RemoveMarket_ClearsAllHandles() public {
        vm.prank(owner);
        vault.addMarket(CONDITION_A, YES_A, NO_A);

        vm.prank(owner);
        vault.removeMarket(CONDITION_A);

        assertFalse(vault.isConditionWhitelisted(CONDITION_A), "conditionId still whitelisted after removeMarket");
        assertFalse(vault.isTokenWhitelisted(YES_A), "YES token still whitelisted after removeMarket (orphaned)");
        assertFalse(vault.isTokenWhitelisted(NO_A), "NO token still whitelisted after removeMarket (orphaned)");
        assertEq(vault.marketOf(YES_A), bytes32(0), "marketOf(YES) still resolves after removeMarket");
        assertEq(vault.marketOf(NO_A), bytes32(0), "marketOf(NO) still resolves after removeMarket");
    }

    /// @notice WHTL-02 — `removeMarket` emits `MarketRemoved(conditionId)`.
    function test_RemoveMarket_EmitsEvent() public {
        vm.prank(owner);
        vault.addMarket(CONDITION_A, YES_A, NO_A);

        vm.expectEmit(true, false, false, true, address(vault));
        emit PolymarketVault.MarketRemoved(CONDITION_A);
        vm.prank(owner);
        vault.removeMarket(CONDITION_A);
    }

    /// @notice WHTL-02 — `removeMarket` on a never-added conditionId reverts
    ///         `MarketNotWhitelisted`; no misleading `MarketRemoved` event is
    ///         emitted for a market that was never whitelisted (Pitfall 4).
    function test_RemoveMarket_NotWhitelistedReverts() public {
        vm.prank(owner);
        vm.expectRevert(PolymarketVault.MarketNotWhitelisted.selector);
        vault.removeMarket(CONDITION_A);
    }

    /// @notice WHTL-02 — PITFALL-4 GUARD: `removeMarket` on a never-added
    ///         conditionId emits NO `MarketRemoved` event. The revert in
    ///         `test_RemoveMarket_NotWhitelistedReverts` proves the call fails,
    ///         but a hypothetical implementation that emitted `MarketRemoved`
    ///         *before* the not-whitelisted check would still pass that test —
    ///         the revert rolls the event back. This test records all logs and
    ///         asserts none were emitted, so the event-ordering regression
    ///         Pitfall 4 warns about fails the suite directly rather than being
    ///         left to code review. See 02-RESEARCH.md § Pitfall 4.
    function test_RemoveMarket_NotWhitelistedEmitsNoEvent() public {
        vm.recordLogs();
        vm.prank(owner);
        vm.expectRevert(PolymarketVault.MarketNotWhitelisted.selector);
        vault.removeMarket(CONDITION_A);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 0, "MarketRemoved emitted for a never-whitelisted market");
    }

    /// @notice WHTL-02 — a non-owner caller cannot remove a market. The trading
    ///         key AND a generic attacker both revert `OwnableUnauthorizedAccount`.
    function test_RemoveMarket_NonOwnerReverts() public {
        vm.prank(owner);
        vault.addMarket(CONDITION_A, YES_A, NO_A);

        vm.prank(tradingKey);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, tradingKey));
        vault.removeMarket(CONDITION_A);

        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.removeMarket(CONDITION_A);
    }

    /// @notice WHTL-02 — a previously removed market can be re-added; removal
    ///         fully cleared storage, so the token ids are no longer mapped and
    ///         the `TokenAlreadyMapped` collision check passes on re-add.
    function test_RemoveThenReAdd() public {
        vm.prank(owner);
        vault.addMarket(CONDITION_A, YES_A, NO_A);

        vm.prank(owner);
        vault.removeMarket(CONDITION_A);

        // Re-add must succeed — storage was fully cleared by removeMarket.
        vm.prank(owner);
        vault.addMarket(CONDITION_A, YES_A, NO_A);

        assertTrue(vault.isConditionWhitelisted(CONDITION_A), "conditionId not whitelisted after re-add");
        assertTrue(vault.isTokenWhitelisted(YES_A), "YES token not whitelisted after re-add");
        assertTrue(vault.isTokenWhitelisted(NO_A), "NO token not whitelisted after re-add");
        assertEq(vault.marketOf(YES_A), CONDITION_A, "marketOf(YES) did not resolve to CONDITION_A after re-add");
        assertEq(vault.marketOf(NO_A), CONDITION_A, "marketOf(NO) did not resolve to CONDITION_A after re-add");
    }

    // --- WHTL-03: query surface ---

    /// @notice WHTL-03 — with nothing added, the query helpers return the safe
    ///         default for an unknown conditionId and an unknown tokenId.
    function test_Query_UnknownReturnsFalse() public view {
        assertFalse(vault.isConditionWhitelisted(CONDITION_A), "unknown conditionId reported whitelisted");
        assertFalse(vault.isTokenWhitelisted(YES_A), "unknown tokenId reported whitelisted");
        assertEq(vault.marketOf(YES_A), bytes32(0), "marketOf(unknown) did not return zero");
    }

    /// @notice WHTL-03 — `isConditionWhitelisted(bytes32(0))` returns false by
    ///         construction: `addMarket` rejects a zero conditionId, so the zero
    ///         key can never hold a non-zero record (Pitfall 5).
    function test_Query_ZeroConditionFalse() public view {
        assertFalse(vault.isConditionWhitelisted(bytes32(0)), "zero conditionId reported whitelisted");
    }
}
