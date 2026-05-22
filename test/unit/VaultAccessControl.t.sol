// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { PolymarketVault } from "../../src/PolymarketVault.sol";
import { MockERC20 } from "./mocks/MockERC20.sol";
import { MockERC1155 } from "./mocks/MockERC1155.sol";

/// @title VaultAccessControlTest
/// @notice Unit tests for the `PolymarketVault` two-role access-control model
///         (ACCS-01..06, WTHD-03). Proves offline:
///         - the owner (withdrawal key) and the trading key are distinct roles;
///         - the owner can rotate, revoke, and emergency-pause the trading key;
///         - emergency pause gates trading actions ONLY — owner withdrawal still
///           succeeds while paused (ROADMAP Phase 1 success criterion 4);
///         - two-step ownership transfer — control moves only after the pending
///           owner calls `acceptOwnership()`;
///         - the vault exposes no generic/arbitrary external call (ACCS-06) and
///           the trading key has zero callable path to move assets or change
///           admin state (WTHD-03).
///
/// @dev    WTHD-03 ENUMERATION GUARD — EXTENSIBLE CHECKLIST FOR LATER PHASES.
///         `test_NoGenericCallSurface` carries an inline enumeration of EVERY
///         external/public state-mutating selector the vault exposes and the
///         gate on each. Phase 1 ships ZERO `onlyTradingKey` entrypoints. Every
///         later phase that adds a trading entrypoint MUST extend that comment
///         block AND extend `test_NoTradingKeyEntrypoint` to assert the new
///         entrypoint cannot reach an external recipient. This checklist is the
///         load-bearing WTHD-03 guard — do not let it go stale.
contract VaultAccessControlTest is Test {
    PolymarketVault internal vault;
    MockERC20 internal usdc;
    MockERC1155 internal ctf;

    address internal owner = makeAddr("owner");
    address internal tradingKey = makeAddr("tradingKey");
    address internal newOwner = makeAddr("newOwner");
    address internal newKey = makeAddr("newKey");
    address internal attacker = makeAddr("attacker");
    address internal recipient = makeAddr("recipient");

    uint256 internal constant ERC20_AMOUNT = 1_000e6;
    uint256 internal constant CTF_ID = 42;
    uint256 internal constant CTF_AMOUNT = 7e18;

    function setUp() public {
        usdc = new MockERC20();
        ctf = new MockERC1155();
        vault = new PolymarketVault(owner, tradingKey);
    }

    // --- ACCS-01: the owner and trading-key roles are distinct ---

    /// @notice ACCS-01 — the withdrawal key (owner) and the trading key are
    ///         separate addresses set independently at construction.
    function test_RolesSeparate() public view {
        assertEq(vault.owner(), owner, "owner role not set to the owner address");
        assertEq(vault.tradingKey(), tradingKey, "trading-key role not set to the trading-key address");
        assertTrue(owner != tradingKey, "owner and trading-key roles collapsed to one address");
    }

    // --- ACCS-02: the owner can rotate the trading key; non-owners cannot ---

    /// @notice ACCS-02 — `setTradingKey` rotates the role, emits
    ///         `TradingKeyRotated(previous, new)`, and is owner-gated.
    function test_RotateTradingKey() public {
        // Owner-success path — assert the rotation event then the storage write.
        vm.expectEmit(true, true, false, true, address(vault));
        emit PolymarketVault.TradingKeyRotated(tradingKey, newKey);
        vm.prank(owner);
        vault.setTradingKey(newKey);
        assertEq(vault.tradingKey(), newKey, "trading key was not rotated to the new address");

        // Non-owner path — an attacker cannot rotate the trading key.
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.setTradingKey(attacker);
    }

    // --- ACCS-03: the owner can revoke the trading key; non-owners cannot ---

    /// @notice ACCS-03 — `revokeTradingKey()` and `setTradingKey(address(0))`
    ///         both zero the trading-key role; the revoke path is owner-gated.
    function test_RevokeTradingKey() public {
        // Explicit revoke alias zeroes the role.
        vm.prank(owner);
        vault.revokeTradingKey();
        assertEq(vault.tradingKey(), address(0), "revokeTradingKey did not zero the trading key");

        // Rotating to address(0) achieves the same revocation.
        vm.prank(owner);
        vault.setTradingKey(newKey);
        assertEq(vault.tradingKey(), newKey, "trading key was not re-set before the second revoke");
        vm.prank(owner);
        vault.setTradingKey(address(0));
        assertEq(vault.tradingKey(), address(0), "setTradingKey(address(0)) did not revoke the trading key");

        // Non-owner path — an attacker cannot revoke the trading key.
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.revokeTradingKey();
    }

    // --- ACCS-04: emergency pause gates trading actions ONLY ---

    /// @notice ACCS-04 — `pause()`/`unpause()` toggle the `paused` flag and emit
    ///         `Paused`/`Unpaused`. The load-bearing assertion: while
    ///         `paused() == true` the owner can STILL withdraw both an ERC-20
    ///         and an ERC-1155 — emergency pause must never lock the owner out
    ///         of fund recovery (Pitfall 1 / ROADMAP Phase 1 success criterion
    ///         4). Both `pause` and `unpause` are owner-gated.
    function test_PauseGatesTradingOnly() public {
        // Pause — assert the event then the flag.
        vm.expectEmit(true, false, false, true, address(vault));
        emit PolymarketVault.Paused(owner);
        vm.prank(owner);
        vault.pause();
        assertTrue(vault.paused(), "pause() did not set the paused flag");

        // Fund the vault while paused.
        usdc.mint(address(vault), ERC20_AMOUNT);
        ctf.mint(address(vault), CTF_ID, CTF_AMOUNT);

        // Owner ERC-20 withdrawal MUST succeed while paused.
        vm.prank(owner);
        vault.withdrawERC20(usdc, recipient, ERC20_AMOUNT);
        assertEq(usdc.balanceOf(recipient), ERC20_AMOUNT, "owner ERC-20 withdrawal was blocked while paused");
        assertEq(usdc.balanceOf(address(vault)), 0, "vault ERC-20 balance did not drop while paused");

        // Owner ERC-1155 withdrawal MUST succeed while paused.
        vm.prank(owner);
        vault.withdrawERC1155(ctf, CTF_ID, recipient, CTF_AMOUNT);
        assertEq(ctf.balanceOf(recipient, CTF_ID), CTF_AMOUNT, "owner ERC-1155 withdrawal was blocked while paused");
        assertEq(ctf.balanceOf(address(vault), CTF_ID), 0, "vault ERC-1155 balance did not drop while paused");

        // Unpause — assert the event then the flag.
        vm.expectEmit(true, false, false, true, address(vault));
        emit PolymarketVault.Unpaused(owner);
        vm.prank(owner);
        vault.unpause();
        assertFalse(vault.paused(), "unpause() did not clear the paused flag");

        // Non-owner pause/unpause paths — an attacker cannot toggle the flag.
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.pause();

        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.unpause();
    }

    // --- ACCS-05: two-step ownership transfer ---

    /// @notice ACCS-05 — `transferOwnership` only sets the pending owner;
    ///         control moves to `newOwner` ONLY after `newOwner` itself calls
    ///         `acceptOwnership()`. A non-pending-owner accept reverts —
    ///         an attacker cannot seize ownership of a pending transfer.
    function test_TwoStepOwnership() public {
        // Step 1 — owner proposes the transfer. Ownership does NOT move yet.
        vm.prank(owner);
        vault.transferOwnership(newOwner);
        assertEq(vault.owner(), owner, "ownership moved before the pending owner accepted");
        assertEq(vault.pendingOwner(), newOwner, "pending owner was not set by transferOwnership");

        // An attacker cannot accept a transfer it is not the pending owner of.
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.acceptOwnership();

        // Step 2 — the pending owner accepts; ownership moves and the pending
        // slot is cleared.
        vm.prank(newOwner);
        vault.acceptOwnership();
        assertEq(vault.owner(), newOwner, "ownership did not move to the pending owner on accept");
        assertEq(vault.pendingOwner(), address(0), "pending owner was not cleared after accept");
    }

    // --- ACCS-06 / WTHD-03: no generic call surface, no trading-key path ---

    /// @notice ACCS-06 / WTHD-03 — the vault exposes NO generic/arbitrary
    ///         external call. Foundry has no ABI-introspection cheatcode, so
    ///         this test pairs a runtime assertion (no call-forwarding
    ///         fallback) with the inline enumeration checklist below.
    ///
    /// @dev    EXTERNAL-MUTATOR ENUMERATION — THE EXTENSIBLE WTHD-03 GUARD.
    ///         Every external/public state-mutating selector the vault exposes,
    ///         and the gate on each. EVERY later phase that adds an entrypoint
    ///         MUST update this list and `test_NoTradingKeyEntrypoint`.
    ///
    ///         | Selector                          | Gate              | Generic? |
    ///         |-----------------------------------|-------------------|----------|
    ///         | setTradingKey(address)            | onlyOwner         | no       |
    ///         | revokeTradingKey()                | onlyOwner         | no       |
    ///         | pause()                           | onlyOwner         | no       |
    ///         | unpause()                         | onlyOwner         | no       |
    ///         | withdrawERC20(...)                | onlyOwner         | no       |
    ///         | withdrawERC1155(...)              | onlyOwner         | no       |
    ///         | transferOwnership(address)        | onlyOwner         | no       |
    ///         | acceptOwnership()                 | pendingOwner-gated| no       |
    ///         | addMarket(bytes32,uint256,uint256)| onlyOwner         | no       |
    ///         | removeMarket(bytes32)             | onlyOwner         | no       |
    ///         | onERC1155Received(...)            | receiver-hook     | no       |
    ///         | onERC1155BatchReceived(...)       | receiver-hook     | no       |
    ///
    ///         Phase 2 added the whitelist-admin pair `addMarket` / `removeMarket`;
    ///         both are owner-gated (config admin, never trading-key-callable) —
    ///         the trading key has no path to influence the market whitelist (T2).
    ///
    ///         NONE is generic (no `execute(address,bytes)`, no multicall, no
    ///         delegatecall, no `approve`, no `setApprovalForAll`) and NONE is
    ///         `onlyTradingKey` — Phase 1 ships zero trading-key entrypoints.
    ///         There is no such function to call, so the absence of those
    ///         selectors is structural, not merely untested (Task-1 coverage
    ///         confirms every admin selector is owner-gated).
    ///
    ///         `grep -c 'onlyTradingKey' src/PolymarketVault.sol` returns 1 —
    ///         the modifier is DEFINED but applied to no function this phase.
    function test_NoGenericCallSurface() public {
        // Fund the vault so a successful generic call would have assets to move.
        usdc.mint(address(vault), ERC20_AMOUNT);

        // A raw low-level call carrying an unknown selector. With no
        // call-forwarding `fallback()`/`receive()`, the EVM has no function to
        // dispatch to and the call fails — `success == false`. A vault with a
        // generic-call escape hatch would instead forward and could succeed.
        bytes memory unknownPayload = abi.encodeWithSelector(
            bytes4(keccak256("execute(address,bytes)")),
            address(usdc),
            abi.encodeWithSignature("transfer(address,uint256)", attacker, ERC20_AMOUNT)
        );
        (bool success,) = address(vault).call(unknownPayload);
        assertFalse(success, "vault dispatched an unknown selector - a call-forwarding fallback exists");

        // A bare unknown selector with a random payload — same expectation.
        (bool bareSuccess,) = address(vault).call(abi.encodePacked(bytes4(0xdeadbeef), bytes32(uint256(1))));
        assertFalse(bareSuccess, "vault accepted an arbitrary unknown selector");

        // The funds never moved — no generic path drained the vault.
        assertEq(usdc.balanceOf(address(vault)), ERC20_AMOUNT, "an unknown-selector call moved assets out of the vault");
        assertEq(usdc.balanceOf(attacker), 0, "an unknown-selector call leaked assets to the attacker");
    }

    /// @notice WTHD-03 — the trading key has ZERO callable path to move assets
    ///         or change admin state. Pranking as the trading key against every
    ///         external mutator that exists, each reverts: the admin functions
    ///         revert `OwnableUnauthorizedAccount` (the trading key is not the
    ///         owner). Phase 1 ships no `onlyTradingKey` entrypoint at all.
    /// @dev    Phase 3+ adds `onlyTradingKey` trading entrypoints. Each new
    ///         entrypoint MUST be added here with an assertion that it cannot
    ///         reach an external recipient — the trading key may shuffle value
    ///         between USDC and whitelisted outcome tokens INSIDE the vault and
    ///         nothing else.
    function test_NoTradingKeyEntrypoint() public {
        usdc.mint(address(vault), ERC20_AMOUNT);
        ctf.mint(address(vault), CTF_ID, CTF_AMOUNT);

        bytes memory notOwner = abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, tradingKey);

        // Asset-moving functions — the trading key cannot withdraw either type.
        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.withdrawERC20(usdc, attacker, ERC20_AMOUNT);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.withdrawERC1155(ctf, CTF_ID, attacker, CTF_AMOUNT);

        // Admin functions — the trading key cannot change any admin state.
        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.setTradingKey(attacker);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.revokeTradingKey();

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.pause();

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.unpause();

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.transferOwnership(attacker);

        // Whitelist-admin functions (Phase 2) — the trading key cannot mutate
        // the market whitelist. Non-zero placeholder ids are fine: each call
        // reverts at the `onlyOwner` gate before any argument is inspected, so
        // the trading key has zero path to whitelist a shady market (threat T2).
        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.addMarket(bytes32(uint256(1)), 1, 2);

        vm.prank(tradingKey);
        vm.expectRevert(notOwner);
        vault.removeMarket(bytes32(uint256(1)));

        // The vault still holds every asset — no trading-key call moved value.
        assertEq(usdc.balanceOf(address(vault)), ERC20_AMOUNT, "a trading-key call moved ERC-20 out of the vault");
        assertEq(
            ctf.balanceOf(address(vault), CTF_ID), CTF_AMOUNT, "a trading-key call moved ERC-1155 out of the vault"
        );
    }
}
